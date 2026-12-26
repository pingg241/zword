/*
 * zword: pinyin input method engine, C interface.
 *
 * An engine holds the dictionaries and is shared by sessions. A session is
 * one input context (one text field, one window). After every key event read
 * the session state back: text to commit, the preedit, and the candidates.
 *
 * Strings are UTF-8 and owned by the session; a returned pointer stays valid
 * until the next call that changes that session. Engine functions are
 * thread-safe; a single session must be used from one thread at a time.
 */
#ifndef ZWORD_H
#define ZWORD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ZWORD_VERSION_MAJOR 0
#define ZWORD_VERSION_MINOR 1
#define ZWORD_VERSION_PATCH 0

typedef struct zword_engine zword_engine;
typedef struct zword_session zword_session;

/* Error codes */
enum {
    ZWORD_OK = 0,
    ZWORD_ERR_NOT_FOUND = 1,   /* dictionary file missing or unreadable */
    ZWORD_ERR_BAD_DICT = 2,    /* not a zword dictionary, or corrupt */
    ZWORD_ERR_VERSION = 3,     /* dictionary built by another version */
    ZWORD_ERR_NO_MEMORY = 4,
    ZWORD_ERR_IO = 5,
    ZWORD_ERR_INVALID = 6
};

/* Key codes: printable ASCII is passed as itself; other keys use X11 keysym
 * values (frontends on X11/Wayland can pass keysyms through unchanged). */
#define ZWORD_KEY_BACKSPACE 0xff08u
#define ZWORD_KEY_TAB       0xff09u
#define ZWORD_KEY_RETURN    0xff0du
#define ZWORD_KEY_ESCAPE    0xff1bu
#define ZWORD_KEY_HOME      0xff50u
#define ZWORD_KEY_LEFT      0xff51u
#define ZWORD_KEY_UP        0xff52u
#define ZWORD_KEY_RIGHT     0xff53u
#define ZWORD_KEY_DOWN      0xff54u
#define ZWORD_KEY_PAGE_UP   0xff55u
#define ZWORD_KEY_PAGE_DOWN 0xff56u
#define ZWORD_KEY_END       0xff57u
#define ZWORD_KEY_KP_ENTER  0xff8du
#define ZWORD_KEY_SHIFT_L   0xffe1u
#define ZWORD_KEY_SHIFT_R   0xffe2u
#define ZWORD_KEY_DELETE    0xffffu

/* Modifier bits (same values as X11 / IBus / Fcitx masks). */
#define ZWORD_MOD_SHIFT   (1u << 0)
#define ZWORD_MOD_LOCK    (1u << 1)
#define ZWORD_MOD_CONTROL (1u << 2)
#define ZWORD_MOD_ALT     (1u << 3)
#define ZWORD_MOD_SUPER   ((1u << 6) | (1u << 26))
#define ZWORD_MOD_RELEASE (1u << 30)

/* "0.1.0" */
const char *zword_version(void);

/* Opens the binary dictionary built by `dictc`. `user_dict_path` may be NULL
 * (nothing is learned to disk); a missing user file is created on save.
 * Returns NULL on failure and stores the reason in *error if error != NULL. */
zword_engine *zword_engine_open(const char *dict_path, const char *user_dict_path, int *error);

/* Saves the user dictionary (if changed) and frees the engine. All sessions
 * must be freed first. */
void zword_engine_close(zword_engine *engine);

/* Writes the user dictionary now if it changed. Returns ZWORD_OK or an error. */
int zword_engine_save(zword_engine *engine);

zword_session *zword_session_new(zword_engine *engine);
void zword_session_free(zword_session *session);

/* Feeds a key event. Pass release events too (ZWORD_MOD_RELEASE), at least
 * for Shift: tapping Shift alone toggles Chinese/English mode.
 * Returns 1 if zword consumed the key, 0 if the application should get it. */
int zword_session_process_key(zword_session *session, uint32_t key, uint32_t modifiers);

/* Clears the composition without committing. */
void zword_session_reset(zword_session *session);

/* 1 while the user is typing pinyin. */
int zword_session_is_composing(const zword_session *session);

/* Text to insert into the application, or NULL if none. Calling this
 * consumes it: the next call returns NULL until more text is committed. */
const char *zword_session_take_commit(zword_session *session);

/* What to show inline: chosen words followed by the pinyin still being typed,
 * e.g. "中国ren'min". Empty string when not composing. */
const char *zword_session_preedit(zword_session *session);
/* Cursor position in the preedit, in bytes. */
size_t zword_session_preedit_cursor(const zword_session *session);

/* Candidates on the current page. */
size_t zword_session_candidate_count(const zword_session *session);
const char *zword_session_candidate(zword_session *session, size_t index);
/* Index of the highlighted candidate on the current page. */
size_t zword_session_highlight(const zword_session *session);
/* Number of candidates over all pages. */
size_t zword_session_total_candidates(const zword_session *session);
size_t zword_session_page(const zword_session *session);
int zword_session_has_prev_page(const zword_session *session);
int zword_session_has_next_page(const zword_session *session);
int zword_session_prev_page(zword_session *session);
int zword_session_next_page(zword_session *session);

/* Picks a candidate on the current page (0-based), as if clicked.
 * Returns 1 if this committed text (see zword_session_take_commit). */
int zword_session_select(zword_session *session, size_t index);

/* Removes the learned word behind a candidate on the current page from the
 * user dictionary. Returns 1 if something was removed. */
int zword_session_forget(zword_session *session, size_t index);

/* Candidates per page, 1..10 (default 6). */
void zword_session_set_page_size(zword_session *session, size_t size);

/* English (pass-through) mode. */
int zword_session_ascii_mode(const zword_session *session);
void zword_session_set_ascii_mode(zword_session *session, int on);

/* Whether choices are recorded in the user dictionary (default 1). */
void zword_session_set_learning(zword_session *session, int on);

#ifdef __cplusplus
}
#endif

#endif /* ZWORD_H */
