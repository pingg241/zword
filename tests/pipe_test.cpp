// Windows: lets zword_client.h start zword-server.exe (from the directory
// given as argv[1], which must also hold zword.dict) and talks to it over
// the named pipe, as the text service does.
#include "zword_client.h"

#include <cstdio>
#include <string>

static int failures = 0;
#define CHECK(cond)                                                                      \
    do {                                                                                 \
        if (!(cond)) {                                                                   \
            std::fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                                  \
        }                                                                                \
    } while (0)

int wmain(int argc, wchar_t **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: pipe-test DIR\n");
        return 2;
    }
    std::wstring server = std::wstring(argv[1]) + L"\\zword-server.exe";
    const wchar_t *pipe = L"\\\\.\\pipe\\zword-pipe-test";
    // The server picks its pipe name from USERNAME; use a test name.
    SetEnvironmentVariableW(L"USERNAME", L"pipe-test");

    zword::Client c;
    CHECK(c.connect(pipe, server.c_str(), 5000));
    zword::State st;
    for (const char *p = "zhongguo"; *p; p++) c.key(static_cast<unsigned char>(*p), 0, st);
    CHECK(st.composing && st.preedit == "zhong'guo");
    CHECK(!st.candidates.empty() && st.candidates[0] == "中国");
    CHECK(c.key(' ', 0, st) && st.commit == "中国");

    // A second client gets its own session.
    zword::Client d;
    CHECK(d.connect(pipe, nullptr, 5000));
    zword::State sd;
    CHECK(d.key('n', 0, sd) && sd.preedit == "n");
    CHECK(c.key('a', 0, st) && st.preedit == "a");

    if (failures) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    std::printf("pipe-test: all checks passed\n");
    return 0;
}
