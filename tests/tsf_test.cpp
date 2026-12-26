// Windows: types pinyin into a RichEdit control with the zword text service
// active and checks the text that ends up in the control. The DLL must be
// registered (regsvr32) and zword-server.exe + zword.dict must sit next to it.
//   tsf-test
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <msctf.h>
#include <richedit.h>

#include <cstdio>
#include <string>

#include "globals.h"  // kClsid, kProfileGuid, kLangId

#ifndef TF_IPPMF_FORPROCESS
#define TF_IPPMF_FORPROCESS 0x10000000
#endif
#ifndef TF_IPPMF_DONTCARECURRENTINPUTLANGUAGE
#define TF_IPPMF_DONTCARECURRENTINPUTLANGUAGE 0x00000004
#endif

namespace zword {
HINSTANCE g_module = nullptr;  // globals.h declares it; unused here.
}

static void pump(DWORD ms) {
    DWORD end = GetTickCount() + ms;
    MSG msg;
    while (static_cast<LONG>(end - GetTickCount()) > 0) {
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        Sleep(5);
    }
}

static std::string utf8(const std::wstring &w) {
    if (w.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    std::string s(static_cast<size_t>(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), &s[0], n, nullptr, nullptr);
    return s;
}

static std::string text(HWND edit) {
    wchar_t buf[512];
    int n = GetWindowTextW(edit, buf, 512);
    return utf8(std::wstring(buf, static_cast<size_t>(n > 0 ? n : 0)));
}

static bool g_post = false;
static HWND g_edit = nullptr;

static void key(WORD vk) {
    if (g_post) {
        UINT scan = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
        PostMessageW(g_edit, WM_KEYDOWN, vk, 1 | (scan << 16));
        pump(60);
        PostMessageW(g_edit, WM_KEYUP, vk, 1 | (scan << 16) | (1u << 30) | (1u << 31));
    } else {
        INPUT in[2] = {};
        in[0].type = in[1].type = INPUT_KEYBOARD;
        in[0].ki.wVk = in[1].ki.wVk = vk;
        in[1].ki.dwFlags = KEYEVENTF_KEYUP;
        SendInput(2, in, sizeof(INPUT));
    }
    pump(120);
}

static void typeStr(const char *s) {
    for (; *s; s++) {
        char c = *s;
        if (c >= 'a' && c <= 'z') key(static_cast<WORD>('A' + (c - 'a')));
        else if (c >= '0' && c <= '9') key(static_cast<WORD>(c));
        else if (c == ' ') key(VK_SPACE);
    }
}

static int failures = 0;
static void expect(HWND edit, const char *want) {
    pump(300);
    std::string got = text(edit);
    std::printf("text: \"%s\" (want \"%s\")\n", got.c_str(), want);
    if (got != want) failures++;
}

int wmain() {
    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    std::printf("CoInitializeEx: 0x%08lx\n", static_cast<unsigned long>(hr));

    LoadLibraryW(L"Msftedit.dll");
    WNDCLASSW wc{};
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"ZwordTsfTest";
    RegisterClassW(&wc);
    HWND main = CreateWindowExW(0, wc.lpszClassName, L"zword tsf test", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 100, 100,
                                600, 200, nullptr, nullptr, wc.hInstance, nullptr);
    HWND edit = CreateWindowExW(0, MSFTEDIT_CLASS, L"", WS_CHILD | WS_VISIBLE | WS_BORDER | ES_MULTILINE, 10, 10, 560,
                                120, main, nullptr, wc.hInstance, nullptr);
    g_edit = edit;
    std::printf("windows: main=%p edit=%p\n", static_cast<void *>(main), static_cast<void *>(edit));
    SendMessageW(edit, EM_SETEDITSTYLE, SES_USECTF, SES_USECTF);
    ShowWindow(main, SW_SHOW);
    SetForegroundWindow(main);
    SetFocus(edit);
    pump(500);

    ITfInputProcessorProfiles *profiles = nullptr;
    hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_ITfInputProcessorProfiles,
                          reinterpret_cast<void **>(&profiles));
    std::printf("InputProcessorProfiles: 0x%08lx\n", static_cast<unsigned long>(hr));
    if (profiles) {
        hr = profiles->EnableLanguageProfile(zword::kClsid, zword::kLangId, zword::kProfileGuid, TRUE);
        std::printf("EnableLanguageProfile: 0x%08lx\n", static_cast<unsigned long>(hr));
        profiles->Release();
    }

    ITfInputProcessorProfileMgr *mgr = nullptr;
    hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                          IID_ITfInputProcessorProfileMgr, reinterpret_cast<void **>(&mgr));
    if (!mgr) {
        std::printf("no ITfInputProcessorProfileMgr: 0x%08lx\n", static_cast<unsigned long>(hr));
        return 1;
    }
    hr = mgr->ActivateProfile(TF_PROFILETYPE_INPUTPROCESSOR, zword::kLangId, zword::kClsid, zword::kProfileGuid,
                              nullptr, TF_IPPMF_FORPROCESS | TF_IPPMF_DONTCARECURRENTINPUTLANGUAGE);
    std::printf("ActivateProfile: 0x%08lx\n", static_cast<unsigned long>(hr));
    pump(1500);  // the text service starts zword-server on activation

    TF_INPUTPROCESSORPROFILE active{};
    hr = mgr->GetActiveProfile(GUID_TFCAT_TIP_KEYBOARD, &active);
    bool ours = SUCCEEDED(hr) && IsEqualCLSID(active.clsid, zword::kClsid);
    std::printf("GetActiveProfile: 0x%08lx, zword active: %s\n", static_cast<unsigned long>(hr), ours ? "yes" : "no");
    mgr->Release();
    if (!ours) failures++;

    std::printf("foreground is ours: %s\n", GetForegroundWindow() == main ? "yes" : "no");
    SetFocus(edit);
    typeStr("nihao ");
    std::string got = text(edit);
    if (got != "你好") {
        std::printf("SendInput gave \"%s\"; retrying with posted messages\n", got.c_str());
        SetWindowTextW(edit, L"");
        g_post = true;
        typeStr("nihao ");
    }
    expect(edit, "你好");
    typeStr("zhongguo1");
    expect(edit, "你好中国");
    typeStr("jintiantianqihenhao ");
    expect(edit, "你好中国今天天气很好");

    DestroyWindow(main);
    CoUninitialize();
    std::printf(failures ? "tsf-test: %d check(s) failed\n" : "tsf-test: all checks passed\n", failures);
    return failures ? 1 : 0;
}
