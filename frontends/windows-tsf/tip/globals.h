// Shared declarations for the zword TSF text service.
#pragma once

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <msctf.h>
#include <olectl.h>

#include <string>

// Declarations the mingw headers lack.
#ifndef TF_CLIENTID_NULL
#define TF_CLIENTID_NULL 0
#endif

#ifndef __ITfTextInputProcessorEx_INTERFACE_DEFINED__
#define __ITfTextInputProcessorEx_INTERFACE_DEFINED__
struct ITfTextInputProcessorEx : public ITfTextInputProcessor {
    virtual HRESULT STDMETHODCALLTYPE ActivateEx(ITfThreadMgr *ptim, TfClientId tid, DWORD dwFlags) = 0;
};
// {6E4E2102-F9CD-433D-B496-303CE03A6507}
inline constexpr IID IID_ITfTextInputProcessorEx = {0x6e4e2102, 0xf9cd, 0x433d, {0xb4, 0x96, 0x30, 0x3c, 0xe0, 0x3a, 0x65, 0x07}};
#endif

namespace zword {

extern HINSTANCE g_module;

// {CE146475-E3B9-42F4-9A3C-8D27CE7A57ED}
inline constexpr CLSID kClsid = {0xce146475, 0xe3b9, 0x42f4, {0x9a, 0x3c, 0x8d, 0x27, 0xce, 0x7a, 0x57, 0xed}};
// {0893996A-760C-44C3-A0FD-0239A0F3C1FF}
inline constexpr GUID kProfileGuid = {0x0893996a, 0x760c, 0x44c3, {0xa0, 0xfd, 0x02, 0x39, 0xa0, 0xf3, 0xc1, 0xff}};
inline constexpr LANGID kLangId = MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED);
inline constexpr wchar_t kDisplayName[] = L"Zword 拼音";

void DllAddRef();
void DllRelease();

// UTF-8 <-> UTF-16.
std::wstring Widen(const std::string &s);
// Number of UTF-16 units in the first `bytes` bytes of a UTF-8 string.
LONG Utf16Length(const std::string &s, size_t bytes);

// Directory of this DLL, with a trailing backslash.
std::wstring ModuleDir();

// Appends a line to the file named by the ZWORD_TSF_LOG environment
// variable, if set. For diagnosing the text service on a real machine.
void Log(const char *fmt, ...);

}  // namespace zword
