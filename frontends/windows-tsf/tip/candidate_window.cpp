#include "candidate_window.h"

#include <windowsx.h>

namespace zword {

namespace {

constexpr wchar_t kClassName[] = L"ZwordCandidateWindow";
constexpr COLORREF kBackground = RGB(0xfb, 0xfb, 0xfb);
constexpr COLORREF kBorder = RGB(0xc8, 0xc8, 0xc8);
constexpr COLORREF kText = RGB(0x20, 0x20, 0x20);
constexpr COLORREF kDim = RGB(0x80, 0x80, 0x80);
constexpr COLORREF kHighlight = RGB(0x2b, 0x6c, 0xd8);
constexpr COLORREF kHighlightText = RGB(0xff, 0xff, 0xff);

bool RegisterClassOnce(WNDPROC proc) {
    static bool done = false;
    if (done) return true;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_IME | CS_DROPSHADOW;
    wc.lpfnWndProc = proc;
    wc.hInstance = g_module;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kClassName;
    done = RegisterClassExW(&wc) != 0 || GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
    return done;
}

}  // namespace

CandidateWindow::CandidateWindow(std::function<void(size_t)> onSelect, std::function<void(int)> onPage)
    : onSelect_(std::move(onSelect)), onPage_(std::move(onPage)) {}

CandidateWindow::~CandidateWindow() {
    if (hwnd_) DestroyWindow(hwnd_);
    if (font_) DeleteObject(font_);
    if (smallFont_) DeleteObject(smallFont_);
}

bool CandidateWindow::Create() {
    if (hwnd_) return true;
    if (!RegisterClassOnce(&CandidateWindow::WndProc)) return false;
    hwnd_ = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE, kClassName, L"", WS_POPUP, 0, 0, 1, 1,
                            nullptr, nullptr, g_module, nullptr);
    if (!hwnd_) return false;
    SetWindowLongPtrW(hwnd_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));

    HDC screen = GetDC(nullptr);
    scale_ = MulDiv(GetDeviceCaps(screen, LOGPIXELSY), 100, 96);
    ReleaseDC(nullptr, screen);
    auto make = [&](int px) {
        return CreateFontW(-MulDiv(px, scale_, 100), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                           OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH,
                           L"Microsoft YaHei UI");
    };
    font_ = make(18);
    smallFont_ = make(13);
    return true;
}

void CandidateWindow::Update(const State &st, POINT anchor) {
    if (!st.composing || st.candidates.empty()) {
        Hide();
        return;
    }
    if (!Create()) return;
    preedit_ = Widen(st.preedit);
    items_.clear();
    for (const auto &c : st.candidates) items_.push_back(Widen(c));
    highlight_ = st.highlight;
    hasPrev_ = st.hasPrev;
    hasNext_ = st.hasNext;

    HDC dc = GetDC(hwnd_);
    Layout(dc);
    ReleaseDC(hwnd_, dc);

    // Keep the window on the monitor that holds the caret.
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    GetMonitorInfoW(MonitorFromPoint(anchor, MONITOR_DEFAULTTONEAREST), &mi);
    int x = anchor.x, y = anchor.y + 2;
    if (x + size_.cx > mi.rcWork.right) x = mi.rcWork.right - size_.cx;
    if (x < mi.rcWork.left) x = mi.rcWork.left;
    if (y + size_.cy > mi.rcWork.bottom) y = anchor.y - size_.cy - 24;
    SetWindowPos(hwnd_, HWND_TOPMOST, x, y, size_.cx, size_.cy, SWP_NOACTIVATE | SWP_SHOWWINDOW);
    InvalidateRect(hwnd_, nullptr, TRUE);
}

void CandidateWindow::Hide() {
    if (hwnd_) ShowWindow(hwnd_, SW_HIDE);
}

void CandidateWindow::Layout(HDC dc) {
    const int pad = MulDiv(6, scale_, 100);
    const int gap = MulDiv(12, scale_, 100);
    HGDIOBJ old = SelectObject(dc, smallFont_);
    SIZE pre{};
    GetTextExtentPoint32W(dc, preedit_.c_str(), static_cast<int>(preedit_.size()), &pre);
    SelectObject(dc, font_);

    int x = pad;
    int top = pad + pre.cy + pad / 2;
    int rowH = 0;
    itemRects_.clear();
    for (size_t i = 0; i < items_.size(); i++) {
        std::wstring label = std::to_wstring((i + 1) % 10) + L"." + items_[i];
        SIZE sz{};
        GetTextExtentPoint32W(dc, label.c_str(), static_cast<int>(label.size()), &sz);
        itemRects_.push_back(RECT{x - pad / 2, top, x + sz.cx + pad / 2, top + sz.cy});
        x += sz.cx + gap;
        rowH = sz.cy > rowH ? sz.cy : rowH;
    }
    SIZE arrow{};
    GetTextExtentPoint32W(dc, L"◀", 1, &arrow);
    prevRect_ = RECT{x, top, x + arrow.cx + pad, top + rowH};
    nextRect_ = RECT{prevRect_.right, top, prevRect_.right + arrow.cx + pad, top + rowH};
    if (hasPrev_ || hasNext_) x = nextRect_.right;
    SelectObject(dc, old);
    size_.cx = (x > pre.cx + 2 * pad ? x : pre.cx + 2 * pad) + pad;
    size_.cy = top + rowH + pad;
}

void CandidateWindow::Paint(HDC dc) {
    RECT rc{0, 0, size_.cx, size_.cy};
    HBRUSH bg = CreateSolidBrush(kBackground);
    FillRect(dc, &rc, bg);
    DeleteObject(bg);
    HBRUSH border = CreateSolidBrush(kBorder);
    FrameRect(dc, &rc, border);
    DeleteObject(border);
    SetBkMode(dc, TRANSPARENT);

    const int pad = MulDiv(6, scale_, 100);
    HGDIOBJ old = SelectObject(dc, smallFont_);
    SetTextColor(dc, kDim);
    TextOutW(dc, pad, pad, preedit_.c_str(), static_cast<int>(preedit_.size()));

    SelectObject(dc, font_);
    for (size_t i = 0; i < items_.size(); i++) {
        RECT r = itemRects_[i];
        std::wstring label = std::to_wstring((i + 1) % 10) + L"." + items_[i];
        if (static_cast<int>(i) == highlight_) {
            HBRUSH hb = CreateSolidBrush(kHighlight);
            FillRect(dc, &r, hb);
            DeleteObject(hb);
            SetTextColor(dc, kHighlightText);
        } else {
            SetTextColor(dc, kText);
        }
        TextOutW(dc, r.left + pad / 2, r.top, label.c_str(), static_cast<int>(label.size()));
    }
    if (hasPrev_ || hasNext_) {
        SetTextColor(dc, hasPrev_ ? kText : kBorder);
        TextOutW(dc, prevRect_.left + pad / 2, prevRect_.top, L"◀", 1);
        SetTextColor(dc, hasNext_ ? kText : kBorder);
        TextOutW(dc, nextRect_.left + pad / 2, nextRect_.top, L"▶", 1);
    }
    SelectObject(dc, old);
}

int CandidateWindow::HitTest(POINT pt) const {
    for (size_t i = 0; i < itemRects_.size(); i++) {
        if (PtInRect(&itemRects_[i], pt)) return static_cast<int>(i);
    }
    if ((hasPrev_ || hasNext_) && PtInRect(&prevRect_, pt)) return -2;
    if ((hasPrev_ || hasNext_) && PtInRect(&nextRect_, pt)) return -3;
    return -1;
}

LRESULT CALLBACK CandidateWindow::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto *self = reinterpret_cast<CandidateWindow *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    switch (msg) {
    case WM_MOUSEACTIVATE:
        // Never take focus from the application.
        return MA_NOACTIVATE;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        if (self) self->Paint(dc);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_ERASEBKGND:
        return 1;
    case WM_LBUTTONUP: {
        if (!self) break;
        POINT pt{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        int hit = self->HitTest(pt);
        if (hit >= 0 && self->onSelect_) self->onSelect_(static_cast<size_t>(hit));
        else if (hit == -2 && self->hasPrev_ && self->onPage_) self->onPage_(-1);
        else if (hit == -3 && self->hasNext_ && self->onPage_) self->onPage_(1);
        return 0;
    }
    default:
        break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace zword
