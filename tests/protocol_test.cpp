// Runs zword-server on a Unix socket and drives it with the same client code
// the Windows text service uses (frontends/windows-tsf/tip/zword_client.h).
//   protocol-test SERVER_EXE DICT
#include "zword_client.h"

#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <string>

static int failures = 0;
#define CHECK(cond)                                                                      \
    do {                                                                                 \
        if (!(cond)) {                                                                   \
            std::fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                                  \
        }                                                                                \
    } while (0)

static void type(zword::Client &c, const char *keys, zword::State &st) {
    for (const char *p = keys; *p; p++) c.key(static_cast<unsigned char>(*p), 0, st);
}

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: protocol-test SERVER DICT\n");
        return 2;
    }
    char dir[] = "/tmp/zword-proto-XXXXXX";
    if (!mkdtemp(dir)) return 1;
    const std::string sock = std::string(dir) + "/s";
    const std::string user = std::string(dir) + "/user.txt";

    pid_t pid = fork();
    if (pid == 0) {
        execl(argv[1], argv[1], "--socket", sock.c_str(), "--dict", argv[2], "--user", user.c_str(), (char *)nullptr);
        _exit(127);
    }

    zword::Client a, b;
    bool ok = false;
    for (int i = 0; i < 100 && !ok; i++) {
        usleep(20000);
        ok = a.connectUnix(sock.c_str());
    }
    CHECK(ok);
    CHECK(b.connectUnix(sock.c_str()));

    zword::State st;
    type(a, "zhongguo", st);
    CHECK(st.handled && st.composing);
    CHECK(st.preedit == "zhong'guo");
    CHECK(st.cursor == st.preedit.size());
    CHECK(st.candidates.size() == 6 && st.candidates[0] == "中国");
    CHECK(st.hasNext && !st.hasPrev);

    // A second connection is an independent session.
    zword::State sb;
    CHECK(b.key('n', 0, sb) && sb.preedit == "n");
    CHECK(a.page(1, st) && st.page == 1 && st.hasPrev);
    CHECK(a.page(-1, st) && st.page == 0);

    CHECK(a.key(' ', 0, st));
    CHECK(st.commit == "中国" && !st.composing);

    type(a, "nihao", st);
    CHECK(a.select(0, st) && st.commit == "你好");

    CHECK(a.key('c', 4 /* control */, st) && !st.handled);
    CHECK(a.key(',', 0, st) && st.commit == "，");

    CHECK(a.setAscii(true, st) && st.asciiMode);
    CHECK(a.key('a', 0, st) && !st.handled);
    CHECK(a.setAscii(false, st) && !st.asciiMode);

    type(b, "i", sb);
    CHECK(b.reset(sb) && !sb.composing);
    CHECK(a.save(st));

    a.close();
    b.close();
    kill(pid, SIGTERM);
    waitpid(pid, nullptr, 0);
    std::string rm = std::string("rm -rf ") + dir;
    if (std::system(rm.c_str()) != 0) return 1;

    if (failures) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    std::printf("protocol-test: all checks passed\n");
    return 0;
}
