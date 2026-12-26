// COM entry points and registration of the zword text service.
#include "globals.h"
#include "text_service.h"

#include <cstdarg>
#include <cstdio>
#include <new>

namespace zword {

HINSTANCE g_module = nullptr;
static LONG g_refs = 0;

void DllAddRef() { InterlockedIncrement(&g_refs); }
void DllRelease() { InterlockedDecrement(&g_refs); }

std::wstring Widen(const std::string &s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
    std::wstring out(static_cast<size_t>(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), &out[0], n);
    return out;
}

LONG Utf16Length(const std::string &s, size_t bytes) {
    if (bytes > s.size()) bytes = s.size();
    if (bytes == 0) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(bytes), nullptr, 0);
}

std::wstring ModuleDir() {
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(g_module, path, MAX_PATH);
    std::wstring dir(path, n);
    size_t slash = dir.find_last_of(L"\\/");
    return slash == std::wstring::npos ? L"" : dir.substr(0, slash + 1);
}

void Log(const char *fmt, ...) {
    static int enabled = -1;
    static wchar_t path[MAX_PATH];
    if (enabled < 0) enabled = GetEnvironmentVariableW(L"ZWORD_TSF_LOG", path, MAX_PATH) > 0 ? 1 : 0;
    if (!enabled) return;
    char line[1024];
    int n = std::snprintf(line, sizeof(line), "[%lu:%lu] ", GetCurrentProcessId(), GetCurrentThreadId());
    va_list ap;
    va_start(ap, fmt);
    int m = std::vsnprintf(line + n, sizeof(line) - n - 2, fmt, ap);
    va_end(ap);
    if (m < 0) m = 0;
    size_t len = static_cast<size_t>(n) + (static_cast<size_t>(m) < sizeof(line) - n - 2 ? m : sizeof(line) - n - 3);
    line[len++] = '\n';
    HANDLE h = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_ALWAYS,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return;
    DWORD written;
    WriteFile(h, line, static_cast<DWORD>(len), &written, nullptr);
    CloseHandle(h);
}

namespace {

// Categories this text service belongs to. The TIPCAP GUIDs are missing
// from the mingw headers, so they are spelled out here.
const GUID kTipCapImmersive = {0x13a016df, 0x560b, 0x46cd, {0x94, 0x7a, 0x4c, 0x3a, 0xf1, 0xe0, 0xe3, 0x5d}};
const GUID kTipCapSysTray = {0x25504fb4, 0x7bab, 0x4bc1, {0x9c, 0x69, 0xcf, 0x81, 0x89, 0x0f, 0x0e, 0xf5}};

class ClassFactory : public IClassFactory {
public:
    STDMETHODIMP QueryInterface(REFIID riid, void **ppv) override {
        if (riid == IID_IUnknown || riid == IID_IClassFactory) {
            *ppv = static_cast<IClassFactory *>(this);
            DllAddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override {
        DllAddRef();
        return 2;
    }
    STDMETHODIMP_(ULONG) Release() override {
        DllRelease();
        return 1;
    }
    STDMETHODIMP CreateInstance(IUnknown *outer, REFIID riid, void **ppv) override {
        if (!ppv) return E_INVALIDARG;
        *ppv = nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        auto *svc = new (std::nothrow) TextService();
        if (!svc) return E_OUTOFMEMORY;
        HRESULT hr = svc->QueryInterface(riid, ppv);
        svc->Release();
        return hr;
    }
    STDMETHODIMP LockServer(BOOL lock) override {
        if (lock) DllAddRef();
        else DllRelease();
        return S_OK;
    }
};

ClassFactory g_factory;

std::wstring ClsidString() {
    wchar_t buf[64];
    StringFromGUID2(kClsid, buf, 64);
    return buf;
}

bool SetRegString(HKEY root, const std::wstring &key, const wchar_t *name, const std::wstring &value) {
    HKEY h;
    if (RegCreateKeyExW(root, key.c_str(), 0, nullptr, 0, KEY_WRITE, nullptr, &h, nullptr) != ERROR_SUCCESS)
        return false;
    LONG r = RegSetValueExW(h, name, 0, REG_SZ, reinterpret_cast<const BYTE *>(value.c_str()),
                            static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
    RegCloseKey(h);
    return r == ERROR_SUCCESS;
}

HRESULT RegisterCom() {
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(g_module, path, MAX_PATH);
    const std::wstring key = L"CLSID\\" + ClsidString();
    if (!SetRegString(HKEY_CLASSES_ROOT, key, nullptr, kDisplayName)) return E_FAIL;
    if (!SetRegString(HKEY_CLASSES_ROOT, key + L"\\InprocServer32", nullptr, path)) return E_FAIL;
    if (!SetRegString(HKEY_CLASSES_ROOT, key + L"\\InprocServer32", L"ThreadingModel", L"Apartment")) return E_FAIL;
    return S_OK;
}

void UnregisterCom() {
    const std::wstring key = L"CLSID\\" + ClsidString();
    RegDeleteTreeW(HKEY_CLASSES_ROOT, key.c_str());
}

HRESULT RegisterProfile() {
    ITfInputProcessorProfileMgr *mgr = nullptr;
    HRESULT hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_ITfInputProcessorProfileMgr, reinterpret_cast<void **>(&mgr));
    if (FAILED(hr)) return hr;
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(g_module, path, MAX_PATH);
    hr = mgr->RegisterProfile(kClsid, kLangId, kProfileGuid, kDisplayName,
                              static_cast<ULONG>(wcslen(kDisplayName)), path, n, 0, nullptr, 0, TRUE, 0);
    mgr->Release();
    if (FAILED(hr)) return hr;

    ITfCategoryMgr *cat = nullptr;
    hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, IID_ITfCategoryMgr,
                          reinterpret_cast<void **>(&cat));
    if (FAILED(hr)) return hr;
    const GUID *cats[] = {&GUID_TFCAT_TIP_KEYBOARD, &kTipCapImmersive, &kTipCapSysTray};
    for (const GUID *g : cats) cat->RegisterCategory(kClsid, *g, kClsid);
    cat->Release();
    return S_OK;
}

void UnregisterProfile() {
    ITfInputProcessorProfileMgr *mgr = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_ITfInputProcessorProfileMgr, reinterpret_cast<void **>(&mgr)))) {
        mgr->UnregisterProfile(kClsid, kLangId, kProfileGuid, 0);
        mgr->Release();
    }
    ITfCategoryMgr *cat = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, IID_ITfCategoryMgr,
                                   reinterpret_cast<void **>(&cat)))) {
        const GUID *cats[] = {&GUID_TFCAT_TIP_KEYBOARD, &kTipCapImmersive, &kTipCapSysTray};
        for (const GUID *g : cats) cat->UnregisterCategory(kClsid, *g, kClsid);
        cat->Release();
    }
}

}  // namespace
}  // namespace zword

using namespace zword;

extern "C" BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_module = instance;
        DisableThreadLibraryCalls(instance);
    }
    return TRUE;
}

extern "C" HRESULT WINAPI DllGetClassObject(REFCLSID clsid, REFIID riid, void **ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (clsid != kClsid) return CLASS_E_CLASSNOTAVAILABLE;
    Log("DllGetClassObject");
    return g_factory.QueryInterface(riid, ppv);
}

extern "C" HRESULT WINAPI DllCanUnloadNow() { return g_refs > 0 ? S_FALSE : S_OK; }

extern "C" HRESULT WINAPI DllRegisterServer() {
    HRESULT hr = RegisterCom();
    if (SUCCEEDED(hr)) hr = RegisterProfile();
    Log("DllRegisterServer hr=0x%08lx", static_cast<unsigned long>(hr));
    if (FAILED(hr)) {
        UnregisterProfile();
        UnregisterCom();
    }
    return hr;
}

extern "C" HRESULT WINAPI DllUnregisterServer() {
    UnregisterProfile();
    UnregisterCom();
    return S_OK;
}
