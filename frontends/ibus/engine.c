/*
 * IBus engine for zword. ibus-daemon starts this program (see zword.xml);
 * each IBus input context gets an engine object holding one zword session,
 * and all sessions share one zword engine (the dictionaries).
 *
 *   ibus-engine-zword --ibus     started by ibus-daemon
 *   ibus-engine-zword            registers its own component (for testing)
 */
#include <ibus.h>
#include <stdlib.h>
#include <string.h>
#include <zword.h>

#ifndef ZWORD_DICT_PATH
#define ZWORD_DICT_PATH "/usr/share/zword/zword.dict"
#endif
#ifndef ZWORD_LIBEXECDIR
#define ZWORD_LIBEXECDIR "/usr/libexec"
#endif

typedef struct {
    IBusEngine parent;
    zword_session *session;
    IBusLookupTable *table;
    IBusPropList *props;
    IBusProperty *mode_prop;
} IBusZwordEngine;

typedef struct {
    IBusEngineClass parent;
} IBusZwordEngineClass;

static zword_engine *g_engine = NULL;
static guint g_save_timer = 0;

GType ibus_zword_engine_get_type(void);
G_DEFINE_TYPE(IBusZwordEngine, ibus_zword_engine, IBUS_TYPE_ENGINE)

static char *user_dict_path(void) {
    const char *env = g_getenv("ZWORD_USER_DICT");
    if (env && *env) return g_strdup(env);
    return g_build_filename(g_get_user_data_dir(), "zword", "user.txt", NULL);
}

static zword_engine *shared_engine(void) {
    if (g_engine) return g_engine;
    const char *dict = g_getenv("ZWORD_DICT");
    if (!dict || !*dict) dict = ZWORD_DICT_PATH;
    char *user = user_dict_path();
    int err = 0;
    g_engine = zword_engine_open(dict, user, &err);
    if (!g_engine) g_warning("zword: cannot open dictionary %s (error %d)", dict, err);
    g_free(user);
    return g_engine;
}

static gboolean save_cb(gpointer data) {
    (void)data;
    if (g_engine) zword_engine_save(g_engine);
    g_save_timer = 0;
    return G_SOURCE_REMOVE;
}

/* Saving after a quiet minute keeps disk writes rare. */
static void schedule_save(void) {
    if (g_save_timer) g_source_remove(g_save_timer);
    g_save_timer = g_timeout_add_seconds(60, save_cb, NULL);
}

static void update_mode_prop(IBusZwordEngine *z) {
    gboolean ascii = z->session && zword_session_ascii_mode(z->session);
    IBusText *label = ibus_text_new_from_static_string(ascii ? "英" : "中");
    ibus_property_set_label(z->mode_prop, label);
    ibus_property_set_symbol(z->mode_prop, ibus_text_new_from_static_string(ascii ? "英" : "中"));
    ibus_engine_update_property(IBUS_ENGINE(z), z->mode_prop);
}

static void update(IBusZwordEngine *z) {
    IBusEngine *e = IBUS_ENGINE(z);
    zword_session *s = z->session;
    if (!s) return;

    const char *commit = zword_session_take_commit(s);
    if (commit) {
        ibus_engine_commit_text(e, ibus_text_new_from_string(commit));
        schedule_save();
    }

    if (!zword_session_is_composing(s)) {
        ibus_engine_hide_preedit_text(e);
        ibus_engine_hide_lookup_table(e);
        ibus_engine_hide_auxiliary_text(e);
        return;
    }

    const char *pre = zword_session_preedit(s);
    IBusText *text = ibus_text_new_from_string(pre);
    glong len = g_utf8_strlen(pre, -1);
    ibus_text_append_attribute(text, IBUS_ATTR_TYPE_UNDERLINE, IBUS_ATTR_UNDERLINE_SINGLE, 0, (guint)len);
    size_t cursor_bytes = zword_session_preedit_cursor(s);
    guint cursor = (guint)g_utf8_pointer_to_offset(pre, pre + cursor_bytes);
    ibus_engine_update_preedit_text_with_mode(e, text, cursor, TRUE, IBUS_ENGINE_PREEDIT_COMMIT);

    /* The lookup table holds one page; zword does the paging. */
    ibus_lookup_table_clear(z->table);
    size_t n = zword_session_candidate_count(s);
    ibus_lookup_table_set_page_size(z->table, n > 0 ? (guint)n : 1);
    for (size_t i = 0; i < n; i++) {
        ibus_lookup_table_append_candidate(z->table, ibus_text_new_from_string(zword_session_candidate(s, i)));
    }
    ibus_lookup_table_set_cursor_pos(z->table, (guint)zword_session_highlight(s));
    ibus_engine_update_lookup_table(e, z->table, n > 0);
}

static gboolean process_key_event(IBusEngine *engine, guint keyval, guint keycode, guint state) {
    (void)keycode;
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (!z->session) return FALSE;
    gboolean was_ascii = zword_session_ascii_mode(z->session);
    uint32_t mods = state & (ZWORD_MOD_SHIFT | ZWORD_MOD_LOCK | ZWORD_MOD_CONTROL | ZWORD_MOD_ALT | ZWORD_MOD_SUPER);
    if (state & IBUS_RELEASE_MASK) mods |= ZWORD_MOD_RELEASE;
    int handled = zword_session_process_key(z->session, keyval, mods);
    update(z);
    if (was_ascii != zword_session_ascii_mode(z->session)) update_mode_prop(z);
    return handled ? TRUE : FALSE;
}

static void reset(IBusEngine *engine) {
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session) zword_session_reset(z->session);
    update(z);
}

static void focus_in(IBusEngine *engine) {
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    ibus_engine_register_properties(engine, z->props);
    IBUS_ENGINE_CLASS(ibus_zword_engine_parent_class)->focus_in(engine);
}

static void focus_out(IBusEngine *engine) {
    reset(engine);
    IBUS_ENGINE_CLASS(ibus_zword_engine_parent_class)->focus_out(engine);
}

static void disable(IBusEngine *engine) {
    reset(engine);
    if (g_engine) zword_engine_save(g_engine);
    IBUS_ENGINE_CLASS(ibus_zword_engine_parent_class)->disable(engine);
}

static void page_up(IBusEngine *engine) {
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session) zword_session_prev_page(z->session);
    update(z);
}

static void page_down(IBusEngine *engine) {
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session) zword_session_next_page(z->session);
    update(z);
}

static void cursor_up(IBusEngine *engine) {
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session) zword_session_process_key(z->session, ZWORD_KEY_UP, 0);
    update(z);
}

static void cursor_down(IBusEngine *engine) {
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session) zword_session_process_key(z->session, ZWORD_KEY_DOWN, 0);
    update(z);
}

static void candidate_clicked(IBusEngine *engine, guint index, guint button, guint state) {
    (void)button;
    (void)state;
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session) zword_session_select(z->session, index);
    update(z);
}

static void property_activate(IBusEngine *engine, const gchar *name, guint state) {
    (void)state;
    IBusZwordEngine *z = (IBusZwordEngine *)engine;
    if (z->session && strcmp(name, "mode") == 0) {
        zword_session_set_ascii_mode(z->session, !zword_session_ascii_mode(z->session));
        update(z);
        update_mode_prop(z);
    }
}

static void ibus_zword_engine_init(IBusZwordEngine *z) {
    zword_engine *e = shared_engine();
    z->session = e ? zword_session_new(e) : NULL;
    z->table = ibus_lookup_table_new(6, 0, TRUE, FALSE);
    g_object_ref_sink(z->table);
    ibus_lookup_table_set_orientation(z->table, IBUS_ORIENTATION_SYSTEM);
    z->props = ibus_prop_list_new();
    g_object_ref_sink(z->props);
    z->mode_prop = ibus_property_new("mode", PROP_TYPE_NORMAL, ibus_text_new_from_static_string("中"), NULL,
                                     ibus_text_new_from_static_string("中/英切换 (Shift)"), TRUE, TRUE,
                                     PROP_STATE_UNCHECKED, NULL);
    g_object_ref_sink(z->mode_prop);
    ibus_prop_list_append(z->props, z->mode_prop);
}

static void ibus_zword_engine_destroy(IBusObject *object) {
    IBusZwordEngine *z = (IBusZwordEngine *)object;
    if (z->session) {
        zword_session_free(z->session);
        z->session = NULL;
    }
    g_clear_object(&z->table);
    g_clear_object(&z->mode_prop);
    g_clear_object(&z->props);
    IBUS_OBJECT_CLASS(ibus_zword_engine_parent_class)->destroy(object);
}

static void ibus_zword_engine_class_init(IBusZwordEngineClass *klass) {
    IBusObjectClass *object_class = IBUS_OBJECT_CLASS(klass);
    IBusEngineClass *engine_class = IBUS_ENGINE_CLASS(klass);
    object_class->destroy = ibus_zword_engine_destroy;
    engine_class->process_key_event = process_key_event;
    engine_class->reset = reset;
    engine_class->focus_in = focus_in;
    engine_class->focus_out = focus_out;
    engine_class->disable = disable;
    engine_class->page_up = page_up;
    engine_class->page_down = page_down;
    engine_class->cursor_up = cursor_up;
    engine_class->cursor_down = cursor_down;
    engine_class->candidate_clicked = candidate_clicked;
    engine_class->property_activate = property_activate;
}

static void on_disconnected(IBusBus *bus, gpointer data) {
    (void)bus;
    (void)data;
    if (g_engine) zword_engine_save(g_engine);
    ibus_quit();
}

int main(int argc, char **argv) {
    gboolean by_ibus = FALSE;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--ibus") == 0 || strcmp(argv[i], "-i") == 0) by_ibus = TRUE;
    }
    ibus_init();
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) {
        g_printerr("ibus-engine-zword: cannot connect to ibus-daemon\n");
        return 1;
    }
    g_signal_connect(bus, "disconnected", G_CALLBACK(on_disconnected), NULL);

    IBusFactory *factory = ibus_factory_new(ibus_bus_get_connection(bus));
    ibus_factory_add_engine(factory, "zword", ibus_zword_engine_get_type());

    if (by_ibus) {
        ibus_bus_request_name(bus, "org.freedesktop.IBus.Zword", 0);
    } else {
        IBusComponent *component = ibus_component_new(
            "org.freedesktop.IBus.Zword", "zword pinyin", "0.1.0", "MIT", "zword", "https://github.com/pingg241/zword",
            ZWORD_LIBEXECDIR "/ibus-engine-zword --ibus", "zword");
        ibus_component_add_engine(component,
                                  ibus_engine_desc_new("zword", "Zword 拼音", "zword pinyin input method", "zh_CN",
                                                       "MIT", "zword", "", "us"));
        ibus_bus_register_component(bus, component);
    }
    ibus_main();
    if (g_engine) zword_engine_close(g_engine);
    return 0;
}
