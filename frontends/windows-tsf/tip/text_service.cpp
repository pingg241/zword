#include "text_service.h"

#include <zword.h>

namespace zword {

namespace {

// Maps a Windows key event to a zword key code and modifiers. Returns false
// for keys zword never looks at.
bool MapKey(WPARAM vk, LPARAM lp, bool up, uint32_t &key, uint32_t &mods) {
    mods = 0;
    if (GetKeyState(VK_SHIFT) < 0) mods |= ZWORD_MOD_SHIFT;
    if (GetKeyState(VK_CONTROL) < 0) mods |= ZWORD_MOD_CONTROL;
    if (GetKeyState(VK_MENU) < 0) mods |= ZWORD_MOD_ALT;
    if (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0) mods |= ZWORD_MOD_SUPER;
    if (GetKeyState(VK_CAPITAL) & 1) mods |= ZWORD_MOD_LOCK;
    if (up) mods |= ZWORD_MOD_RELEASE;

    const UINT scan = (lp >> 16) & 0xff;
    switch (vk) {
    case VK_SHIFT: {
        UINT ex = MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX);
        key = ex == VK_RSHIFT ? ZWORD_KEY_SHIFT_R : ZWORD_KEY_SHIFT_L;
        return true;
    }
    case VK_LSHIFT: key = ZWORD_KEY_SHIFT_L; return true;
    case VK_RSHIFT: key = ZWORD_KEY_SHIFT_R; return true;
    case VK_BACK: key = ZWORD_KEY_BACKSPACE; return true;
    case VK_TAB: key = ZWORD_KEY_TAB; return true;
    case VK_RETURN: key = ZWORD_KEY_RETURN; return true;
    case VK_ESCAPE: key = ZWORD_KEY_ESCAPE; return true;
    case VK_SPACE: key = ' '; return true;
    case VK_PRIOR: key = ZWORD_KEY_PAGE_UP; return true;
    case VK_NEXT: key = ZWORD_KEY_PAGE_DOWN; return true;
    case VK_END: key = ZWORD_KEY_END; return true;
    case VK_HOME: key = ZWORD_KEY_HOME; return true;
    case VK_LEFT: key = ZWORD_KEY_LEFT; return true;
    case VK_UP: key = ZWORD_KEY_UP; return true;
    case VK_RIGHT: key = ZWORD_KEY_RIGHT; return true;
    case VK_DOWN: key = ZWORD_KEY_DOWN; return true;
    case VK_DELETE: key = ZWORD_KEY_DELETE; return true;
    default: break;
    }
    if (mods & (ZWORD_MOD_CONTROL | ZWORD_MOD_ALT)) {
        // Shortcuts: report the plain key so zword can let it through.
        if (vk >= 'A' && vk <= 'Z') key = static_cast<uint32_t>(vk - 'A' + 'a');
        else if (vk >= '0' && vk <= '9') key = static_cast<uint32_t>(vk);
        else return false;
        return true;
    }
    // Printable keys: ask the keyboard layout what character this is.
    BYTE state[256];
    if (!GetKeyboardState(state)) return false;
    WCHAR buf[4];
    // Flag 0x4: do not change the keyboard's dead-key state.
    int n = ToUnicode(static_cast<UINT>(vk), scan, state, buf, 4, 0x4);
    if (n == 1 && buf[0] > 0x20 && buf[0] < 0x7f) {
        key = buf[0];
        return true;
    }
    return false;
}

class EditSession : public ITfEditSession {
public:
    EditSession(TextService *svc, ITfContext *ctx, const State &st) : svc_(svc), ctx_(ctx), st_(st) {
        svc_->AddRef();
        ctx_->AddRef();
    }
    virtual ~EditSession() {
        ctx_->Release();
        svc_->Release();
    }

    STDMETHODIMP QueryInterface(REFIID riid, void **ppv) override {
        if (riid == IID_IUnknown || riid == IID_ITfEditSession) {
            *ppv = static_cast<ITfEditSession *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&refs_); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG n = InterlockedDecrement(&refs_);
        if (n == 0) delete this;
        return n;
    }
    STDMETHODIMP DoEditSession(TfEditCookie ec) override {
        svc_->ApplyState(ec, ctx_, st_);
        return S_OK;
    }

private:
    LONG refs_ = 1;
    TextService *svc_;
    ITfContext *ctx_;
    State st_;
};

void SetCaret(TfEditCookie ec, ITfContext *ctx, ITfRange *range, LONG offset, bool atEnd) {
    ITfRange *caret = nullptr;
    if (FAILED(range->Clone(&caret))) return;
    if (atEnd) {
        caret->Collapse(ec, TF_ANCHOR_END);
    } else {
        caret->Collapse(ec, TF_ANCHOR_START);
        LONG moved = 0;
        caret->ShiftStart(ec, offset, &moved, nullptr);
        caret->Collapse(ec, TF_ANCHOR_START);
    }
    TF_SELECTION sel{};
    sel.range = caret;
    sel.style.ase = TF_AE_NONE;
    sel.style.fInterimChar = FALSE;
    ctx->SetSelection(ec, 1, &sel);
    caret->Release();
}

}  // namespace

TextService::TextService() { DllAddRef(); }

TextService::~TextService() { DllRelease(); }

STDMETHODIMP TextService::QueryInterface(REFIID riid, void **ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (riid == IID_IUnknown || riid == IID_ITfTextInputProcessor || riid == IID_ITfTextInputProcessorEx) {
        *ppv = static_cast<ITfTextInputProcessorEx *>(this);
    } else if (riid == IID_ITfThreadMgrEventSink) {
        *ppv = static_cast<ITfThreadMgrEventSink *>(this);
    } else if (riid == IID_ITfKeyEventSink) {
        *ppv = static_cast<ITfKeyEventSink *>(this);
    } else if (riid == IID_ITfCompositionSink) {
        *ppv = static_cast<ITfCompositionSink *>(this);
    }
    if (!*ppv) return E_NOINTERFACE;
    AddRef();
    return S_OK;
}

STDMETHODIMP_(ULONG) TextService::AddRef() { return InterlockedIncrement(&refs_); }

STDMETHODIMP_(ULONG) TextService::Release() {
    LONG n = InterlockedDecrement(&refs_);
    if (n == 0) delete this;
    return n;
}

STDMETHODIMP TextService::Activate(ITfThreadMgr *threadMgr, TfClientId clientId) {
    return ActivateEx(threadMgr, clientId, 0);
}

STDMETHODIMP TextService::ActivateEx(ITfThreadMgr *threadMgr, TfClientId clientId, DWORD) {
    Log("ActivateEx client=%lu", static_cast<unsigned long>(clientId));
    threadMgr_ = threadMgr;
    threadMgr_->AddRef();
    clientId_ = clientId;

    ITfSource *source = nullptr;
    if (SUCCEEDED(threadMgr_->QueryInterface(IID_ITfSource, reinterpret_cast<void **>(&source)))) {
        source->AdviseSink(IID_ITfThreadMgrEventSink, static_cast<ITfThreadMgrEventSink *>(this), &threadMgrCookie_);
        source->Release();
    }
    ITfKeystrokeMgr *keys = nullptr;
    if (SUCCEEDED(threadMgr_->QueryInterface(IID_ITfKeystrokeMgr, reinterpret_cast<void **>(&keys)))) {
        keySinkAdvised_ = SUCCEEDED(keys->AdviseKeyEventSink(clientId_, static_cast<ITfKeyEventSink *>(this), TRUE));
        keys->Release();
    }
    candidates_ = std::make_unique<CandidateWindow>([this](size_t i) { OnCandidateClicked(i); },
                                                    [this](int d) { OnPageClicked(d); });
    bool connected = EnsureConnected();
    Log("ActivateEx keysink=%d server=%d", keySinkAdvised_ ? 1 : 0, connected ? 1 : 0);
    return S_OK;
}

STDMETHODIMP TextService::Deactivate() {
    Log("Deactivate");
    if (composition_) {
        composition_->Release();
        composition_ = nullptr;
    }
    if (compositionContext_) {
        compositionContext_->Release();
        compositionContext_ = nullptr;
    }
    candidates_.reset();
    if (threadMgr_) {
        ITfKeystrokeMgr *keys = nullptr;
        if (keySinkAdvised_ &&
            SUCCEEDED(threadMgr_->QueryInterface(IID_ITfKeystrokeMgr, reinterpret_cast<void **>(&keys)))) {
            keys->UnadviseKeyEventSink(clientId_);
            keys->Release();
        }
        ITfSource *source = nullptr;
        if (threadMgrCookie_ != TF_INVALID_COOKIE &&
            SUCCEEDED(threadMgr_->QueryInterface(IID_ITfSource, reinterpret_cast<void **>(&source)))) {
            source->UnadviseSink(threadMgrCookie_);
            source->Release();
        }
        threadMgr_->Release();
        threadMgr_ = nullptr;
    }
    keySinkAdvised_ = false;
    threadMgrCookie_ = TF_INVALID_COOKIE;
    clientId_ = TF_CLIENTID_NULL;
    State st;
    if (client_.connected()) client_.save(st);
    client_.close();
    return S_OK;
}

bool TextService::EnsureConnected() {
    if (client_.connected()) return true;
    wchar_t user[256];
    DWORD n = 256;
    if (!GetUserNameW(user, &n)) lstrcpyW(user, L"default");
    std::wstring pipe = L"\\\\.\\pipe\\zword-";
    pipe += user;
    std::wstring server = ModuleDir() + L"zword-server.exe";
    return client_.connect(pipe.c_str(), server.c_str());
}

bool TextService::Process(WPARAM wp, LPARAM lp, bool up, bool test, State &st) {
    if (testPending_ && testKey_ == wp && testUp_ == up) {
        // Already sent by OnTestKey*; OnKey* applies it.
        st = testState_;
        if (!test) testPending_ = false;
        return true;
    }
    testPending_ = false;
    uint32_t key = 0, mods = 0;
    if (!MapKey(wp, lp, up, key, mods)) return false;
    // Only Shift releases matter (a Shift tap switches modes).
    if (up && key != ZWORD_KEY_SHIFT_L && key != ZWORD_KEY_SHIFT_R) return false;
    if (!EnsureConnected() || !client_.key(key, mods, st)) {
        Log("key 0x%x: server unavailable", key);
        return false;
    }
    Log("key 0x%x mods 0x%x test=%d -> handled=%d composing=%d commit=%zu preedit=%zu", key, mods, test ? 1 : 0,
        st.handled ? 1 : 0, st.composing ? 1 : 0, st.commit.size(), st.preedit.size());
    if (test) {
        testPending_ = true;
        testKey_ = wp;
        testUp_ = up;
        testState_ = st;
    }
    return true;
}

STDMETHODIMP TextService::OnTestKeyDown(ITfContext *, WPARAM wp, LPARAM lp, BOOL *eaten) {
    State st;
    *eaten = Process(wp, lp, false, true, st) && (st.handled || !st.commit.empty());
    return S_OK;
}

STDMETHODIMP TextService::OnTestKeyUp(ITfContext *, WPARAM wp, LPARAM lp, BOOL *eaten) {
    State st;
    *eaten = Process(wp, lp, true, true, st) && (st.handled || !st.commit.empty());
    return S_OK;
}

STDMETHODIMP TextService::OnKeyDown(ITfContext *ctx, WPARAM wp, LPARAM lp, BOOL *eaten) {
    State st;
    bool ok = Process(wp, lp, false, false, st);
    *eaten = ok && (st.handled || !st.commit.empty());
    if (ok && ctx) Apply(ctx, st, true);
    return S_OK;
}

STDMETHODIMP TextService::OnKeyUp(ITfContext *ctx, WPARAM wp, LPARAM lp, BOOL *eaten) {
    State st;
    bool ok = Process(wp, lp, true, false, st);
    *eaten = ok && (st.handled || !st.commit.empty());
    if (ok && ctx) Apply(ctx, st, true);
    return S_OK;
}

void TextService::Apply(ITfContext *ctx, const State &st, bool sync) {
    if (!st.composing && st.commit.empty() && !composition_) {
        if (candidates_) candidates_->Hide();
        return;
    }
    auto *session = new EditSession(this, ctx, st);
    HRESULT hr = S_OK;
    HRESULT req = ctx->RequestEditSession(clientId_, session, (sync ? TF_ES_SYNC : TF_ES_ASYNCDONTCARE) | TF_ES_READWRITE, &hr);
    Log("RequestEditSession sync=%d -> 0x%08lx/0x%08lx", sync ? 1 : 0, static_cast<unsigned long>(req),
        static_cast<unsigned long>(hr));
    session->Release();
}

void TextService::EndComposition(TfEditCookie ec) {
    if (!composition_) return;
    composition_->EndComposition(ec);
    composition_->Release();
    composition_ = nullptr;
    if (compositionContext_) {
        compositionContext_->Release();
        compositionContext_ = nullptr;
    }
}

void TextService::ApplyState(TfEditCookie ec, ITfContext *ctx, const State &st) {
    if (!st.commit.empty()) {
        std::wstring text = Widen(st.commit);
        ITfRange *range = nullptr;
        if (composition_ && SUCCEEDED(composition_->GetRange(&range))) {
            range->SetText(ec, 0, text.c_str(), static_cast<LONG>(text.size()));
            SetCaret(ec, ctx, range, 0, true);
            range->Release();
            EndComposition(ec);
        } else {
            ITfInsertAtSelection *ias = nullptr;
            if (SUCCEEDED(ctx->QueryInterface(IID_ITfInsertAtSelection, reinterpret_cast<void **>(&ias)))) {
                if (SUCCEEDED(ias->InsertTextAtSelection(ec, 0, text.c_str(), static_cast<LONG>(text.size()), &range))) {
                    SetCaret(ec, ctx, range, 0, true);
                    range->Release();
                }
                ias->Release();
            }
        }
    }

    if (!st.composing) {
        if (composition_) {
            // Escape or reset: remove the pinyin.
            ITfRange *range = nullptr;
            if (SUCCEEDED(composition_->GetRange(&range))) {
                range->SetText(ec, 0, L"", 0);
                range->Release();
            }
            EndComposition(ec);
        }
        if (candidates_) candidates_->Hide();
        return;
    }

    if (!composition_) {
        ITfInsertAtSelection *ias = nullptr;
        ITfContextComposition *cc = nullptr;
        ITfRange *range = nullptr;
        if (SUCCEEDED(ctx->QueryInterface(IID_ITfInsertAtSelection, reinterpret_cast<void **>(&ias))) &&
            SUCCEEDED(ias->InsertTextAtSelection(ec, TF_IAS_QUERYONLY, nullptr, 0, &range)) &&
            SUCCEEDED(ctx->QueryInterface(IID_ITfContextComposition, reinterpret_cast<void **>(&cc)))) {
            if (SUCCEEDED(cc->StartComposition(ec, range, static_cast<ITfCompositionSink *>(this), &composition_)) &&
                composition_) {
                compositionContext_ = ctx;
                compositionContext_->AddRef();
            }
        }
        if (range) range->Release();
        if (cc) cc->Release();
        if (ias) ias->Release();
        if (!composition_) return;
    }

    std::wstring pre = Widen(st.preedit);
    ITfRange *range = nullptr;
    if (FAILED(composition_->GetRange(&range))) return;
    range->SetText(ec, TF_ST_CORRECTION, pre.c_str(), static_cast<LONG>(pre.size()));
    SetCaret(ec, ctx, range, Utf16Length(st.preedit, st.cursor), false);

    POINT anchor{0, 0};
    ITfContextView *view = nullptr;
    if (SUCCEEDED(ctx->GetActiveView(&view))) {
        RECT rc{};
        BOOL clipped = FALSE;
        if (SUCCEEDED(view->GetTextExt(ec, range, &rc, &clipped))) anchor = POINT{rc.left, rc.bottom};
        view->Release();
    }
    range->Release();
    if (candidates_) candidates_->Update(st, anchor);
}

STDMETHODIMP TextService::OnCompositionTerminated(TfEditCookie, ITfComposition *composition) {
    // The application ended the composition (e.g. the user clicked away).
    if (composition == composition_) {
        composition_->Release();
        composition_ = nullptr;
        if (compositionContext_) {
            compositionContext_->Release();
            compositionContext_ = nullptr;
        }
    }
    State st;
    if (client_.connected()) client_.reset(st);
    if (candidates_) candidates_->Hide();
    return S_OK;
}

STDMETHODIMP TextService::OnSetFocus(ITfDocumentMgr *, ITfDocumentMgr *) {
    // Focus moved to another document: drop the half-typed pinyin.
    testPending_ = false;
    State st;
    if (client_.connected()) client_.reset(st);
    if (composition_ && compositionContext_) {
        Apply(compositionContext_, st, false);
    }
    if (candidates_) candidates_->Hide();
    return S_OK;
}

void TextService::OnCandidateClicked(size_t index) {
    State st;
    if (!compositionContext_ || !client_.select(static_cast<uint32_t>(index), st)) return;
    Apply(compositionContext_, st, false);
}

void TextService::OnPageClicked(int dir) {
    State st;
    if (!compositionContext_ || !client_.page(dir, st)) return;
    Apply(compositionContext_, st, false);
}

}  // namespace zword
