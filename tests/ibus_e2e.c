/*
 * End-to-end test of the IBus engine: talks to a private ibus-daemon (see
 * ibus_e2e.sh), switches an input context to zword, sends key events and
 * checks the committed text.
 */
#include <ibus.h>
#include <stdio.h>
#include <string.h>

static GString *committed;
static int failures = 0;

#define CHECK(cond)                                                                \
    do {                                                                           \
        if (!(cond)) {                                                             \
            fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                            \
        }                                                                          \
    } while (0)

static void on_commit(IBusInputContext *ic, IBusText *text, gpointer data) {
    (void)ic;
    (void)data;
    g_string_append(committed, ibus_text_get_text(text));
}

static void pump(void) {
    for (int i = 0; i < 50; i++) {
        while (g_main_context_iteration(NULL, FALSE)) {
        }
        g_usleep(2000);
    }
}

static gboolean key(IBusInputContext *ic, guint keyval, guint state) {
    gboolean r = ibus_input_context_process_key_event(ic, keyval, 0, state);
    return r;
}

static void type(IBusInputContext *ic, const char *s) {
    for (; *s; s++) {
        key(ic, (guchar)*s, 0);
        key(ic, (guchar)*s, IBUS_RELEASE_MASK);
    }
}

static void expect_commit(const char *want) {
    pump();
    if (strcmp(committed->str, want) != 0) {
        fprintf(stderr, "committed \"%s\", want \"%s\"\n", committed->str, want);
        failures++;
    }
    g_string_truncate(committed, 0);
}

int main(void) {
    ibus_init();
    committed = g_string_new("");
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) {
        fprintf(stderr, "cannot connect to ibus-daemon\n");
        return 1;
    }
    IBusInputContext *ic = ibus_bus_create_input_context(bus, "zword-e2e");
    CHECK(ic != NULL);
    if (!ic) return 1;
    g_signal_connect(ic, "commit-text", G_CALLBACK(on_commit), NULL);
    ibus_input_context_set_capabilities(ic, IBUS_CAP_PREEDIT_TEXT | IBUS_CAP_FOCUS);
    ibus_input_context_focus_in(ic);
    ibus_input_context_set_engine(ic, "zword");
    pump();
    IBusEngineDesc *desc = ibus_input_context_get_engine(ic);
    CHECK(desc && strcmp(ibus_engine_desc_get_name(desc), "zword") == 0);

    type(ic, "zhongguo");
    key(ic, IBUS_KEY_space, 0);
    expect_commit("中国");

    type(ic, "jintiantianqihenhao");
    key(ic, IBUS_KEY_1, 0);
    expect_commit("今天天气很好");

    type(ic, "nihao");
    key(ic, IBUS_KEY_comma, 0);
    expect_commit("你好，");

    type(ic, "abc");
    key(ic, IBUS_KEY_Return, 0);
    expect_commit("abc");

    CHECK(!key(ic, IBUS_KEY_c, IBUS_CONTROL_MASK));
    key(ic, IBUS_KEY_Shift_L, 0);
    key(ic, IBUS_KEY_Shift_L, IBUS_SHIFT_MASK | IBUS_RELEASE_MASK);
    CHECK(!key(ic, IBUS_KEY_a, 0));

    if (failures) {
        fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    printf("ibus-e2e: all checks passed\n");
    return 0;
}
