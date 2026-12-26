// The TSF text input processor. It forwards keys to zword-server and applies
// the returned state to the document inside TSF edit sessions.
#pragma once

#include "candidate_window.h"
#include "globals.h"
#include "zword_client.h"

#include <memory>

namespace zword {

class TextService : public ITfTextInputProcessorEx,
                    public ITfThreadMgrEventSink,
                    public ITfKeyEventSink,
                    public ITfCompositionSink {
public:
    TextService();
    virtual ~TextService();

    // IUnknown
    STDMETHODIMP QueryInterface(REFIID riid, void **ppv) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;

    // ITfTextInputProcessor(Ex)
    STDMETHODIMP Activate(ITfThreadMgr *threadMgr, TfClientId clientId) override;
    STDMETHODIMP ActivateEx(ITfThreadMgr *threadMgr, TfClientId clientId, DWORD flags) override;
    STDMETHODIMP Deactivate() override;

    // ITfThreadMgrEventSink
    STDMETHODIMP OnInitDocumentMgr(ITfDocumentMgr *) override { return S_OK; }
    STDMETHODIMP OnUninitDocumentMgr(ITfDocumentMgr *) override { return S_OK; }
    STDMETHODIMP OnSetFocus(ITfDocumentMgr *focus, ITfDocumentMgr *previous) override;
    STDMETHODIMP OnPushContext(ITfContext *) override { return S_OK; }
    STDMETHODIMP OnPopContext(ITfContext *) override { return S_OK; }

    // ITfKeyEventSink
    STDMETHODIMP OnSetFocus(BOOL) override { return S_OK; }
    STDMETHODIMP OnTestKeyDown(ITfContext *ctx, WPARAM wp, LPARAM lp, BOOL *eaten) override;
    STDMETHODIMP OnTestKeyUp(ITfContext *ctx, WPARAM wp, LPARAM lp, BOOL *eaten) override;
    STDMETHODIMP OnKeyDown(ITfContext *ctx, WPARAM wp, LPARAM lp, BOOL *eaten) override;
    STDMETHODIMP OnKeyUp(ITfContext *ctx, WPARAM wp, LPARAM lp, BOOL *eaten) override;
    STDMETHODIMP OnPreservedKey(ITfContext *, REFGUID, BOOL *eaten) override {
        *eaten = FALSE;
        return S_OK;
    }

    // ITfCompositionSink
    STDMETHODIMP OnCompositionTerminated(TfEditCookie ec, ITfComposition *composition) override;

    // Called from the edit session.
    void ApplyState(TfEditCookie ec, ITfContext *ctx, const State &st);

private:
    bool EnsureConnected();
    // Sends a key to the server (or reuses the result of OnTestKey*).
    bool Process(WPARAM wp, LPARAM lp, bool up, bool test, State &st);
    void Apply(ITfContext *ctx, const State &st, bool sync);
    void EndComposition(TfEditCookie ec);
    void OnCandidateClicked(size_t index);
    void OnPageClicked(int dir);

    LONG refs_ = 1;
    ITfThreadMgr *threadMgr_ = nullptr;
    TfClientId clientId_ = TF_CLIENTID_NULL;
    DWORD threadMgrCookie_ = TF_INVALID_COOKIE;
    bool keySinkAdvised_ = false;

    ITfComposition *composition_ = nullptr;
    ITfContext *compositionContext_ = nullptr;

    Client client_;
    std::unique_ptr<CandidateWindow> candidates_;

    // The result of the last OnTestKey* call, reused by OnKey* so each key
    // reaches the server once.
    bool testPending_ = false;
    bool testUp_ = false;
    WPARAM testKey_ = 0;
    State testState_;
};

}  // namespace zword
