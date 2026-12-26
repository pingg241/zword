// Fcitx5 addon for zword. Each input context owns a zword session; all
// sessions share one engine (dictionaries). The engine does the work: this
// file only maps keys in and copies state out.

#include <fcitx-utils/i18n.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/standardpath.h>
#include <fcitx-utils/textformatflags.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addoninstance.h>
#include <fcitx/addonmanager.h>
#include <fcitx/candidatelist.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputcontextmanager.h>
#include <fcitx/inputcontextproperty.h>
#include <fcitx/inputmethodengine.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>
#include <fcitx/text.h>
#include <fcitx/userinterfacemanager.h>

#include <cstdlib>
#include <memory>
#include <string>
#include <vector>

#include <zword.h>

#ifndef ZWORD_DICT_PATH
#define ZWORD_DICT_PATH "/usr/share/zword/zword.dict"
#endif

namespace {

FCITX_DEFINE_LOG_CATEGORY(zword_log, "zword");
#define ZWORD_DEBUG() FCITX_LOGC(zword_log, Debug)
#define ZWORD_ERROR() FCITX_LOGC(zword_log, Error)

class ZwordEngine;

class ZwordState : public fcitx::InputContextProperty {
public:
    ZwordState(zword_engine *engine, fcitx::InputContext *ic)
        : ic_(ic), session_(engine ? zword_session_new(engine) : nullptr) {}
    ~ZwordState() override { zword_session_free(session_); }

    zword_session *session() const { return session_; }
    fcitx::InputContext *ic() const { return ic_; }

private:
    fcitx::InputContext *ic_;
    zword_session *session_;
};

void updateUI(ZwordState *state);

class ZwordCandidate : public fcitx::CandidateWord {
public:
    ZwordCandidate(ZwordState *state, size_t index, std::string text)
        : CandidateWord(fcitx::Text(std::move(text))), state_(state), index_(index) {}

    void select(fcitx::InputContext *) const override {
        zword_session_select(state_->session(), index_);
        updateUI(state_);
    }

private:
    ZwordState *state_;
    size_t index_;
};

// Shows one page of zword's candidates; paging and cursor moves go back to
// the engine so its state stays the single source of truth.
class ZwordCandidateList : public fcitx::CandidateList,
                           public fcitx::PageableCandidateList,
                           public fcitx::CursorMovableCandidateList {
public:
    explicit ZwordCandidateList(ZwordState *state) : state_(state) {
        setPageable(this);
        setCursorMovable(this);
        zword_session *s = state->session();
        size_t n = zword_session_candidate_count(s);
        for (size_t i = 0; i < n; i++) {
            words_.push_back(std::make_unique<ZwordCandidate>(state, i, zword_session_candidate(s, i)));
            labels_.emplace_back(std::to_string((i + 1) % 10) + ". ");
        }
        cursor_ = static_cast<int>(zword_session_highlight(s));
        hasPrev_ = zword_session_has_prev_page(s);
        hasNext_ = zword_session_has_next_page(s);
    }

    const fcitx::Text &label(int idx) const override { return labels_.at(idx); }
    const fcitx::CandidateWord &candidate(int idx) const override { return *words_.at(idx); }
    int size() const override { return static_cast<int>(words_.size()); }
    int cursorIndex() const override { return cursor_; }
    fcitx::CandidateLayoutHint layoutHint() const override { return fcitx::CandidateLayoutHint::NotSet; }

    bool hasPrev() const override { return hasPrev_; }
    bool hasNext() const override { return hasNext_; }
    void prev() override { page(ZWORD_KEY_PAGE_UP); }
    void next() override { page(ZWORD_KEY_PAGE_DOWN); }
    bool usedNextBefore() const override { return true; }

    void prevCandidate() override { page(ZWORD_KEY_UP); }
    void nextCandidate() override { page(ZWORD_KEY_DOWN); }

private:
    void page(uint32_t key) {
        // Rebuilds this list via updateUI; do not touch members afterwards.
        ZwordState *state = state_;
        zword_session_process_key(state->session(), key, 0);
        updateUI(state);
    }

    ZwordState *state_;
    std::vector<std::unique_ptr<ZwordCandidate>> words_;
    std::vector<fcitx::Text> labels_;
    int cursor_ = 0;
    bool hasPrev_ = false;
    bool hasNext_ = false;
};

void updateUI(ZwordState *state) {
    fcitx::InputContext *ic = state->ic();
    zword_session *s = state->session();

    if (const char *commit = zword_session_take_commit(s)) {
        ic->commitString(commit);
    }

    fcitx::InputPanel &panel = ic->inputPanel();
    panel.reset();
    if (zword_session_is_composing(s)) {
        const std::string preedit = zword_session_preedit(s);
        const int cursor = static_cast<int>(zword_session_preedit_cursor(s));
        fcitx::Text text;
        text.append(preedit, fcitx::TextFormatFlag::Underline);
        text.setCursor(cursor);
        if (ic->capabilityFlags().test(fcitx::CapabilityFlag::Preedit)) {
            panel.setClientPreedit(text);
        } else {
            panel.setPreedit(text);
        }
        if (zword_session_candidate_count(s) > 0) {
            panel.setCandidateList(std::make_unique<ZwordCandidateList>(state));
        }
    }
    ic->updatePreedit();
    ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
}

std::string userDictPath() {
    const char *env = std::getenv("ZWORD_USER_DICT");
    if (env && *env) return env;
    return fcitx::StandardPath::global().userDirectory(fcitx::StandardPath::Type::PkgData) + "/zword/user.txt";
}

std::string dictPath() {
    const char *env = std::getenv("ZWORD_DICT");
    if (env && *env) return env;
    return ZWORD_DICT_PATH;
}

class ZwordEngine : public fcitx::InputMethodEngine {
public:
    explicit ZwordEngine(fcitx::Instance *instance)
        : instance_(instance),
          factory_([this](fcitx::InputContext &ic) { return new ZwordState(engine_, &ic); }) {
        int err = 0;
        const std::string dict = dictPath();
        const std::string user = userDictPath();
        engine_ = zword_engine_open(dict.c_str(), user.c_str(), &err);
        if (!engine_) {
            ZWORD_ERROR() << "cannot open dictionary " << dict << " (error " << err << ")";
        }
        instance_->inputContextManager().registerProperty("zwordState", &factory_);
    }

    ~ZwordEngine() override {
        // Sessions belong to input contexts; the factory frees them when it
        // is unregistered with this object.
        factory_.unregister();
        zword_engine_close(engine_);
    }

    void keyEvent(const fcitx::InputMethodEntry &, fcitx::KeyEvent &event) override {
        if (!engine_) return;
        ZwordState *state = event.inputContext()->propertyFor(&factory_);
        zword_session *s = state->session();
        const fcitx::Key &key = event.rawKey();

        uint32_t mods = static_cast<uint32_t>(key.states()) &
                        (ZWORD_MOD_SHIFT | ZWORD_MOD_LOCK | ZWORD_MOD_CONTROL | ZWORD_MOD_ALT | ZWORD_MOD_SUPER);
        if (event.isRelease()) mods |= ZWORD_MOD_RELEASE;

        if (zword_session_process_key(s, static_cast<uint32_t>(key.sym()), mods)) {
            event.filterAndAccept();
        }
        updateUI(state);
    }

    void reset(const fcitx::InputMethodEntry &, fcitx::InputContextEvent &event) override {
        if (!engine_) return;
        ZwordState *state = event.inputContext()->propertyFor(&factory_);
        zword_session_reset(state->session());
        updateUI(state);
    }

    void deactivate(const fcitx::InputMethodEntry &entry, fcitx::InputContextEvent &event) override {
        reset(entry, event);
        save();
    }

    void save() override {
        if (engine_) zword_engine_save(engine_);
    }

    std::string subMode(const fcitx::InputMethodEntry &, fcitx::InputContext &ic) override {
        if (!engine_) return _("Dictionary missing");
        ZwordState *state = ic.propertyFor(&factory_);
        return zword_session_ascii_mode(state->session()) ? "英" : "中";
    }

private:
    fcitx::Instance *instance_;
    zword_engine *engine_ = nullptr;
    fcitx::FactoryFor<ZwordState> factory_;
};

class ZwordEngineFactory : public fcitx::AddonFactory {
public:
    fcitx::AddonInstance *create(fcitx::AddonManager *manager) override {
        return new ZwordEngine(manager->instance());
    }
};

} // namespace

FCITX_ADDON_FACTORY(ZwordEngineFactory);
