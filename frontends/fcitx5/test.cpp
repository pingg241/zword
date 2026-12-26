// Loads the zword addon into a real fcitx5 Instance with fcitx5's test
// frontend, types keys and checks what gets committed.

#include <testfrontend_public.h>
#include <fcitx-utils/eventdispatcher.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/standardpath.h>
#include <fcitx/addonmanager.h>
#include <fcitx/inputmethodgroup.h>
#include <fcitx/inputmethodmanager.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>

#include <cstdio>
#include <cstdlib>
#include <unistd.h>
#include <filesystem>
#include <fstream>
#include <string>

using namespace fcitx;
namespace stdfs = std::filesystem;

static int failures = 0;
#define CHECK(cond)                                                                      \
    do {                                                                                 \
        if (!(cond)) {                                                                   \
            std::fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                                  \
        }                                                                                \
    } while (0)

static void writeFile(const stdfs::path &p, const std::string &content) {
    stdfs::create_directories(p.parent_path());
    std::ofstream(p) << content;
}

static void typeKeys(AddonInstance *tf, ICUUID uuid, const std::string &keys) {
    for (char c : keys) {
        tf->call<ITestFrontend::keyEvent>(uuid, Key(std::string(1, c)), false);
        tf->call<ITestFrontend::keyEvent>(uuid, Key(std::string(1, c)), true);
    }
}

static void run(EventDispatcher *dispatcher, Instance *instance) {
    dispatcher->schedule([dispatcher, instance]() {
        auto *zword = instance->addonManager().addon("zword", true);
        CHECK(zword != nullptr);

        auto group = instance->inputMethodManager().currentGroup();
        group.inputMethodList().clear();
        group.inputMethodList().push_back(InputMethodGroupItem("zword"));
        group.setDefaultInputMethod("zword");
        instance->inputMethodManager().setGroup(group);

        auto *tf = instance->addonManager().addon("testfrontend");
        CHECK(tf != nullptr);
        auto uuid = tf->call<ITestFrontend::createInputContext>("zword-test");
        auto *ic = instance->inputContextManager().findByUUID(uuid);
        CHECK(ic != nullptr);
        CHECK(instance->inputMethod(ic) == "zword");

        // Word input.
        tf->call<ITestFrontend::pushCommitExpectation>("中国");
        typeKeys(tf, uuid, "zhongguo");
        CHECK(!ic->inputPanel().empty());
        CHECK(ic->inputPanel().candidateList() && ic->inputPanel().candidateList()->size() > 1);
        tf->call<ITestFrontend::keyEvent>(uuid, Key("space"), false);

        // Sentence, chosen with a digit.
        tf->call<ITestFrontend::pushCommitExpectation>("今天天气很好");
        typeKeys(tf, uuid, "jintiantianqihenhao1");

        // Selecting through the candidate list API (mouse click path).
        tf->call<ITestFrontend::pushCommitExpectation>("你好");
        typeKeys(tf, uuid, "nihao");
        ic->inputPanel().candidateList()->candidate(0).select(ic);

        // Punctuation conversion.
        tf->call<ITestFrontend::pushCommitExpectation>("，");
        tf->call<ITestFrontend::keyEvent>(uuid, Key("comma"), false);

        // Enter commits the letters.
        tf->call<ITestFrontend::pushCommitExpectation>("abc");
        typeKeys(tf, uuid, "abc");
        tf->call<ITestFrontend::keyEvent>(uuid, Key("Return"), false);

        // Shortcuts are not swallowed.
        CHECK(!tf->call<ITestFrontend::sendKeyEvent>(uuid, Key("Control+c"), false));

        // A Shift tap switches to English: letters go to the app.
        tf->call<ITestFrontend::keyEvent>(uuid, Key("Shift_L"), false);
        tf->call<ITestFrontend::keyEvent>(uuid, Key("Shift+Shift_L"), true);
        CHECK(!tf->call<ITestFrontend::sendKeyEvent>(uuid, Key("a"), false));

        tf->call<ITestFrontend::destroyInputContext>(uuid);
        dispatcher->schedule([dispatcher, instance]() {
            dispatcher->detach();
            instance->exit();
        });
    });
}

int main() {
    const stdfs::path tmp = stdfs::temp_directory_path() / ("zword-fcitx5-test-" + std::to_string(::getpid()));
    const stdfs::path data = tmp / "data";
    // fcitx5 does not install the configs of its test addons.
    writeFile(data / "addon/testfrontend.conf",
              "[Addon]\nName=testfrontend\nCategory=Frontend\nLibrary=libtestfrontend\nType=SharedLibrary\n");
    writeFile(data / "addon/testim.conf",
              "[Addon]\nName=testim\nCategory=InputMethod\nLibrary=libtestim\nType=SharedLibrary\n");
    writeFile(data / "addon/testui.conf",
              "[Addon]\nName=testui\nCategory=UI\nLibrary=libtestui\nType=SharedLibrary\n");
    stdfs::copy_file(stdfs::path(ADDON_BUILD_DIR) / "zword.conf", data / "addon/zword.conf",
                  stdfs::copy_options::overwrite_existing);
    stdfs::create_directories(data / "inputmethod");
    stdfs::copy_file(stdfs::path(ADDON_SOURCE_DIR) / "zword.conf", data / "inputmethod/zword.conf",
                  stdfs::copy_options::overwrite_existing);

    setenv("FCITX_ADDON_DIRS", (std::string(ADDON_BUILD_DIR) + ":" + FCITX5_ADDON_DIR).c_str(), 1);
    setenv("FCITX_DATA_DIRS", (data.string() + ":/usr/share/fcitx5").c_str(), 1);
    setenv("XDG_CONFIG_HOME", (tmp / "config").c_str(), 1);
    setenv("XDG_DATA_HOME", (tmp / "home").c_str(), 1);
    setenv("ZWORD_DICT", ZWORD_TEST_DICT, 1);
    setenv("ZWORD_USER_DICT", (tmp / "user.txt").c_str(), 1);

    char arg0[] = "zword-fcitx5-test";
    char arg1[] = "--disable=all";
    char arg2[] = "--enable=testim,testfrontend,testui,zword";
    char *argv[] = {arg0, arg1, arg2};
    {
        Instance instance(3, argv);
        instance.addonManager().registerDefaultLoader(nullptr);
        EventDispatcher dispatcher;
        dispatcher.attach(&instance.eventLoop());
        run(&dispatcher, &instance);
        instance.exec();
    }
    stdfs::remove_all(tmp);
    if (failures) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    std::printf("zword-fcitx5-test: all checks passed\n");
    return 0;
}
