/* Exercises include/zword.h against the real dictionary. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zword.h>

static int failures = 0;

#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                    \
        }                                                                  \
    } while (0)

static void type(zword_session *s, const char *keys) {
    for (const char *p = keys; *p; p++) zword_session_process_key(s, (unsigned char)*p, 0);
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: capi-test DICT\n");
        return 2;
    }
    int err = -1;
    CHECK(zword_engine_open("/nonexistent/zword.dict", NULL, &err) == NULL);
    CHECK(err == ZWORD_ERR_NOT_FOUND);

    zword_engine *e = zword_engine_open(argv[1], NULL, &err);
    CHECK(e != NULL && err == ZWORD_OK);
    if (!e) return 1;
    CHECK(strcmp(zword_version(), "0.1.0") == 0);

    zword_session *s = zword_session_new(e);
    CHECK(!zword_session_is_composing(s));
    CHECK(zword_session_take_commit(s) == NULL);

    type(s, "zhongguo");
    CHECK(zword_session_is_composing(s));
    CHECK(strcmp(zword_session_preedit(s), "zhong'guo") == 0);
    CHECK(zword_session_preedit_cursor(s) == strlen("zhong'guo"));
    CHECK(zword_session_candidate_count(s) == 6);
    CHECK(zword_session_total_candidates(s) > 6);
    CHECK(zword_session_has_next_page(s));
    CHECK(!zword_session_has_prev_page(s));
    /* Candidate strings of one page stay valid together. */
    const char *c0 = zword_session_candidate(s, 0);
    const char *c1 = zword_session_candidate(s, 1);
    CHECK(strcmp(c0, "中国") == 0);
    CHECK(strcmp(c1, "中国") != 0);
    CHECK(zword_session_highlight(s) == 0);

    CHECK(zword_session_process_key(s, ' ', 0) == 1);
    const char *commit = zword_session_take_commit(s);
    CHECK(commit && strcmp(commit, "中国") == 0);
    CHECK(zword_session_take_commit(s) == NULL);
    CHECK(!zword_session_is_composing(s));

    /* Select by index. */
    type(s, "nihao");
    CHECK(zword_session_select(s, 0) == 1);
    commit = zword_session_take_commit(s);
    CHECK(commit && strcmp(commit, "你好") == 0);

    /* Paging. */
    type(s, "shi");
    CHECK(zword_session_next_page(s) == 1);
    CHECK(zword_session_page(s) == 1);
    CHECK(zword_session_prev_page(s) == 1);
    zword_session_set_page_size(s, 9);
    CHECK(zword_session_candidate_count(s) == 9);
    zword_session_reset(s);
    CHECK(!zword_session_is_composing(s));
    CHECK(strcmp(zword_session_preedit(s), "") == 0);

    /* Shortcuts pass through, Shift tap toggles English. */
    CHECK(zword_session_process_key(s, 'c', ZWORD_MOD_CONTROL) == 0);
    zword_session_process_key(s, ZWORD_KEY_SHIFT_L, 0);
    zword_session_process_key(s, ZWORD_KEY_SHIFT_L, ZWORD_MOD_RELEASE);
    CHECK(zword_session_ascii_mode(s));
    CHECK(zword_session_process_key(s, 'a', 0) == 0);
    zword_session_set_ascii_mode(s, 0);
    CHECK(zword_session_process_key(s, 'a', 0) == 1);

    /* NULL handles are tolerated. */
    CHECK(zword_session_process_key(NULL, 'a', 0) == 0);
    zword_session_free(NULL);
    zword_engine_close(NULL);

    zword_session_free(s);
    zword_engine_close(e);
    if (failures) {
        fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    printf("capi-test: all checks passed\n");
    return 0;
}
