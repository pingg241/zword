// The candidate popup: a borderless, non-activating window drawn with GDI.
#pragma once

#include "globals.h"
#include "zword_client.h"

#include <functional>
#include <vector>

namespace zword {

class CandidateWindow {
public:
    // `onSelect(i)` runs when candidate i of the page is clicked; `onPage(d)`
    // when a page arrow is clicked (d = -1 or 1).
    CandidateWindow(std::function<void(size_t)> onSelect, std::function<void(int)> onPage);
    ~CandidateWindow();

    void Update(const State &state, POINT anchor);
    void Hide();

private:
    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
    bool Create();
    void Layout(HDC dc);
    void Paint(HDC dc);
    int HitTest(POINT pt) const;  // candidate index, -2 prev arrow, -3 next arrow, -1 none

    HWND hwnd_ = nullptr;
    HFONT font_ = nullptr;
    HFONT smallFont_ = nullptr;
    int scale_ = 100;  // percent

    std::wstring preedit_;
    std::vector<std::wstring> items_;
    int highlight_ = 0;
    bool hasPrev_ = false;
    bool hasNext_ = false;

    std::vector<RECT> itemRects_;
    RECT prevRect_{}, nextRect_{};
    SIZE size_{};

    std::function<void(size_t)> onSelect_;
    std::function<void(int)> onPage_;
};

}  // namespace zword
