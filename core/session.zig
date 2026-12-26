//! One input context: what the user is composing, the candidate list, and
//! what to send to the application. Frontends feed key events and read the
//! state back after each one.

const std = @import("std");
const pinyin = @import("pinyin.zig");
const rank = @import("rank.zig");
const Engine = @import("engine.zig").Engine;

const SyllableId = pinyin.SyllableId;

/// Key codes: printable ASCII is its own code; other keys use X11 keysym
/// values so the Linux frontends can pass keysyms straight through.
pub const Key = struct {
    pub const backspace: u32 = 0xff08;
    pub const tab: u32 = 0xff09;
    pub const @"return": u32 = 0xff0d;
    pub const escape: u32 = 0xff1b;
    pub const home: u32 = 0xff50;
    pub const left: u32 = 0xff51;
    pub const up: u32 = 0xff52;
    pub const right: u32 = 0xff53;
    pub const down: u32 = 0xff54;
    pub const page_up: u32 = 0xff55;
    pub const page_down: u32 = 0xff56;
    pub const end: u32 = 0xff57;
    pub const kp_enter: u32 = 0xff8d;
    pub const shift_l: u32 = 0xffe1;
    pub const shift_r: u32 = 0xffe2;
    pub const delete: u32 = 0xffff;
};

/// Modifier bits, matching X11/IBus/Fcitx masks.
pub const Mod = struct {
    pub const shift: u32 = 1 << 0;
    pub const lock: u32 = 1 << 1;
    pub const control: u32 = 1 << 2;
    pub const alt: u32 = 1 << 3;
    pub const super: u32 = (1 << 6) | (1 << 26);
    pub const release: u32 = 1 << 30;
};

const Part = struct {
    text: []const u8,
    ids: []const SyllableId,
    sys_text: u32,
};

const Selection = struct {
    text: []const u8,
    /// Input position (in `input`) consumed once this selection is made.
    input_end: usize,
    parts: []const Part,
    learnable: bool,
};

pub const default_page_size = 6;
pub const max_page_size = 10;

pub const Session = struct {
    gpa: std.mem.Allocator,
    engine: *Engine,
    ranker: rank.Ranker,
    /// Holds selections until the composition ends.
    comp: std.heap.ArenaAllocator,
    input: [pinyin.max_input]u8 = undefined,
    input_len: usize = 0,
    /// Input before this position is covered by `selections`.
    consumed: usize = 0,
    selections: std.ArrayList(Selection) = .empty,
    commit_buf: std.ArrayList(u8) = .empty,
    taken_buf: std.ArrayList(u8) = .empty,
    preedit_buf: std.ArrayList(u8) = .empty,
    preedit_cursor: usize = 0,
    page: usize = 0,
    highlight: usize = 0,
    page_size: usize = default_page_size,
    ascii_mode: bool = false,
    /// Shift was pressed and no other key since: a release toggles the mode.
    shift_armed: bool = false,
    double_quote_open: bool = false,
    single_quote_open: bool = false,
    /// Last committed word, for word-pair learning.
    context: [64]u8 = undefined,
    context_len: usize = 0,
    learning: bool = true,

    pub fn init(gpa: std.mem.Allocator, engine: *Engine) Session {
        return .{
            .gpa = gpa,
            .engine = engine,
            .ranker = .init(gpa),
            .comp = .init(gpa),
        };
    }

    pub fn deinit(s: *Session) void {
        s.ranker.deinit();
        s.comp.deinit();
        s.selections.deinit(s.gpa);
        s.commit_buf.deinit(s.gpa);
        s.taken_buf.deinit(s.gpa);
        s.preedit_buf.deinit(s.gpa);
    }

    // -- State queries -------------------------------------------------------

    pub fn isComposing(s: *const Session) bool {
        return s.input_len > 0;
    }

    pub fn candidateCount(s: *const Session) usize {
        return s.ranker.candidates.items.len;
    }

    pub fn candidateText(s: *const Session, i: usize) []const u8 {
        return s.ranker.str(s.ranker.candidates.items[i].text);
    }

    pub fn pageStart(s: *const Session) usize {
        return s.page * s.page_size;
    }

    pub fn pageLen(s: *const Session) usize {
        const total = s.candidateCount();
        const start = s.pageStart();
        if (start >= total) return 0;
        return @min(s.page_size, total - start);
    }

    pub fn hasPrevPage(s: *const Session) bool {
        return s.page > 0;
    }

    pub fn hasNextPage(s: *const Session) bool {
        return s.pageStart() + s.page_size < s.candidateCount();
    }

    pub fn preedit(s: *const Session) []const u8 {
        return s.preedit_buf.items;
    }

    /// Text to send to the application, if any; cleared by `takeCommit`.
    pub fn pendingCommit(s: *const Session) []const u8 {
        return s.commit_buf.items;
    }

    /// Moves pending commit text out. The slice stays valid until the next
    /// call to `takeCommit`.
    pub fn takeCommit(s: *Session) ![]const u8 {
        s.taken_buf.clearRetainingCapacity();
        try s.taken_buf.appendSlice(s.gpa, s.commit_buf.items);
        s.commit_buf.clearRetainingCapacity();
        return s.taken_buf.items;
    }

    pub fn setPageSize(s: *Session, n: usize) void {
        s.page_size = std.math.clamp(n, 1, max_page_size);
        s.page = 0;
        s.highlight = 0;
    }

    // -- Composition -----------------------------------------------------------

    fn remainingStart(s: *const Session) usize {
        var i = s.consumed;
        while (i < s.input_len and s.input[i] == '\'') i += 1;
        return i;
    }

    fn remaining(s: *const Session) []const u8 {
        return s.input[s.remainingStart()..s.input_len];
    }

    fn recompute(s: *Session) !void {
        s.page = 0;
        s.highlight = 0;
        const rem = s.remaining();
        try s.ranker.compute(s.engine, rem, s.context[0..s.context_len]);
        try s.buildPreedit();
    }

    fn buildPreedit(s: *Session) !void {
        s.preedit_buf.clearRetainingCapacity();
        for (s.selections.items) |sel| try s.preedit_buf.appendSlice(s.gpa, sel.text);
        const rem = s.remaining();
        if (rem.len > 0) {
            var segs: [pinyin.max_input]pinyin.Segment = undefined;
            const n = s.ranker.preeditCut(&segs);
            var prev_sep = true;
            for (segs[0..n]) |seg| {
                if (pinyin.Lattice.isSeparator(seg)) {
                    try s.preedit_buf.append(s.gpa, '\'');
                    prev_sep = true;
                    continue;
                }
                if (!prev_sep) try s.preedit_buf.append(s.gpa, '\'');
                try s.preedit_buf.appendSlice(s.gpa, seg.text(rem));
                prev_sep = false;
            }
        }
        s.preedit_cursor = s.preedit_buf.items.len;
    }

    /// Clears the composition without committing anything.
    pub fn reset(s: *Session) void {
        s.input_len = 0;
        s.consumed = 0;
        s.selections.clearRetainingCapacity();
        _ = s.comp.reset(.retain_capacity);
        s.ranker.lattice.build("");
        s.ranker.candidates.clearRetainingCapacity();
        s.preedit_buf.clearRetainingCapacity();
        s.preedit_cursor = 0;
        s.page = 0;
        s.highlight = 0;
    }

    fn appendInput(s: *Session, c: u8) !bool {
        if (s.input_len >= s.input.len) return false;
        if (c == '\'' and (s.input_len == 0 or s.input[s.input_len - 1] == '\'')) return false;
        s.input[s.input_len] = c;
        s.input_len += 1;
        try s.recompute();
        return true;
    }

    fn setContext(s: *Session, text: []const u8) void {
        // Keep the last word whole if it fits.
        const n = @min(text.len, s.context.len);
        if (n < text.len) {
            s.context_len = 0;
            return;
        }
        @memcpy(s.context[0..n], text[0..n]);
        s.context_len = n;
    }

    /// Selects candidate `index` (counted over all pages). Returns true when
    /// this finished the composition and text was committed.
    pub fn select(s: *Session, index: usize) !bool {
        if (index >= s.candidateCount()) return false;
        const r = &s.ranker;
        const cand = r.candidates.items[index];
        const a = s.comp.allocator();

        const parts_idx = r.partsOf(cand);
        const parts = try a.alloc(Part, parts_idx.len);
        var learnable = cand.kind != .raw;
        for (parts_idx, parts) |mi, *p| {
            const m = r.matches.items[mi];
            learnable = learnable and !m.raw;
            p.* = .{
                .text = try a.dupe(u8, r.str(m.text)),
                .ids = try a.dupe(SyllableId, r.idsOf(m.ids)),
                .sys_text = m.sys_text,
            };
        }
        const start = s.remainingStart();
        try s.selections.append(s.gpa, .{
            .text = try a.dupe(u8, s.candidateText(index)),
            .input_end = start + cand.end,
            .parts = parts,
            .learnable = learnable,
        });
        s.consumed = start + cand.end;
        if (s.remainingStart() >= s.input_len) {
            try s.finish(true);
            return true;
        }
        try s.recompute();
        return false;
    }

    /// Commits all selections and ends the composition.
    fn finish(s: *Session, learn: bool) !void {
        const sels = s.selections.items;
        for (sels) |sel| try s.commit_buf.appendSlice(s.gpa, sel.text);
        if (learn and s.learning) s.learnSelections() catch {};
        if (sels.len > 0) {
            const last = sels[sels.len - 1];
            if (last.parts.len > 0) s.setContext(last.parts[last.parts.len - 1].text) else s.setContext(last.text);
        }
        s.reset();
    }

    fn learnSelections(s: *Session) !void {
        const e = s.engine;
        e.lock.lock();
        defer e.lock.unlock();
        const db = &e.user;
        const sels = s.selections.items;

        var prev: []const u8 = s.context[0..s.context_len];
        var all_ids: [32]SyllableId = undefined;
        var n_ids: usize = 0;
        var all_text: [256]u8 = undefined;
        var n_text: usize = 0;
        var whole_ok = sels.len >= 2;
        var n_parts: usize = 0;

        for (sels) |sel| {
            if (!sel.learnable) {
                whole_ok = false;
                prev = "";
                continue;
            }
            for (sel.parts) |p| {
                if (prev.len > 0) try db.learnBigram(prev, p.text);
                prev = p.text;
                n_parts += 1;
                if (n_ids + p.ids.len <= all_ids.len) {
                    @memcpy(all_ids[n_ids..][0..p.ids.len], p.ids);
                    n_ids += p.ids.len;
                } else whole_ok = false;
            }
            if (sel.parts.len == 1) {
                try db.learn(sel.parts[0].ids, sel.parts[0].text);
            } else if (sel.parts.len > 1) {
                // An accepted sentence: remember it as a phrase if short.
                var ids: [8]SyllableId = undefined;
                var n: usize = 0;
                const fits = for (sel.parts) |p| {
                    if (n + p.ids.len > ids.len) break false;
                    @memcpy(ids[n..][0..p.ids.len], p.ids);
                    n += p.ids.len;
                } else true;
                const chars = std.unicode.utf8CountCodepoints(sel.text) catch 99;
                if (fits and n > 0 and chars <= 6) try db.learn(ids[0..n], sel.text);
            }
            if (n_text + sel.text.len <= all_text.len) {
                @memcpy(all_text[n_text..][0..sel.text.len], sel.text);
                n_text += sel.text.len;
            } else whole_ok = false;
        }
        // Several picks in a row make a new phrase ("以词定句").
        if (whole_ok and n_ids <= 8 and n_ids > 0 and n_parts >= 2) {
            try db.learn(all_ids[0..n_ids], all_text[0..n_text]);
        }
    }

    /// Removes the learned word behind candidate `index` from the user
    /// dictionary. Returns true if something was forgotten.
    pub fn forget(s: *Session, index: usize) !bool {
        if (index >= s.candidateCount()) return false;
        const r = &s.ranker;
        const cand = r.candidates.items[index];
        const text = r.str(cand.text);
        var ok = false;
        s.engine.lock.lock();
        for (r.startingAt(0)) |mi| {
            const m = r.matches.items[mi];
            if (m.raw or m.end != cand.end or !std.mem.eql(u8, r.str(m.text), text)) continue;
            if (s.engine.user.forget(r.idsOf(m.ids), text)) ok = true;
        }
        s.engine.lock.unlock();
        if (ok) try s.recompute();
        return ok;
    }

    fn commitRaw(s: *Session) !void {
        for (s.selections.items) |sel| try s.commit_buf.appendSlice(s.gpa, sel.text);
        for (s.remaining()) |c| {
            if (c != '\'') try s.commit_buf.append(s.gpa, c);
        }
        s.context_len = 0;
        s.reset();
    }

    /// Commits the selections plus the best sentence for the rest, without
    /// learning (used when punctuation ends the composition).
    fn commitBest(s: *Session) !void {
        const r = &s.ranker;
        for (s.selections.items) |sel| try s.commit_buf.appendSlice(s.gpa, sel.text);
        const path = rank.Span.of(u32, r.path_parts.items, r.best);
        if (path.len > 0) {
            for (path) |mi| try s.commit_buf.appendSlice(s.gpa, r.str(r.matches.items[mi].text));
            s.setContext(r.str(r.matches.items[path[path.len - 1]].text));
        } else if (s.candidateCount() > 0) {
            try s.commit_buf.appendSlice(s.gpa, s.candidateText(0));
        }
        s.reset();
    }

    fn moveHighlight(s: *Session, delta: isize) void {
        const total = s.candidateCount();
        if (total == 0) return;
        const cur: isize = @intCast(s.pageStart() + s.highlight);
        var next = cur + delta;
        if (next < 0) next = 0;
        if (next >= total) next = @intCast(total - 1);
        const n: usize = @intCast(next);
        s.page = n / s.page_size;
        s.highlight = n % s.page_size;
    }

    pub fn nextPage(s: *Session) bool {
        if (!s.hasNextPage()) return false;
        s.page += 1;
        s.highlight = 0;
        return true;
    }

    pub fn prevPage(s: *Session) bool {
        if (!s.hasPrevPage()) return false;
        s.page -= 1;
        s.highlight = 0;
        return true;
    }

    fn punctuation(s: *Session, c: u8) ?[]const u8 {
        return switch (c) {
            ',' => "，",
            '.' => "。",
            ';' => "；",
            ':' => "：",
            '?' => "？",
            '!' => "！",
            '\\' => "、",
            '(' => "（",
            ')' => "）",
            '[' => "【",
            ']' => "】",
            '{' => "｛",
            '}' => "｝",
            '<' => "《",
            '>' => "》",
            '~' => "～",
            '^' => "……",
            '_' => "——",
            '$' => "￥",
            '"' => blk: {
                s.double_quote_open = !s.double_quote_open;
                break :blk if (s.double_quote_open) "“" else "”";
            },
            '\'' => blk: {
                s.single_quote_open = !s.single_quote_open;
                break :blk if (s.single_quote_open) "‘" else "’";
            },
            else => null,
        };
    }

    // -- Key handling ------------------------------------------------------------

    /// Processes one key event. Returns true if the key was consumed; false
    /// means the frontend should let the application have it.
    pub fn processKey(s: *Session, key: u32, mods: u32) !bool {
        const release = mods & Mod.release != 0;
        const is_shift = key == Key.shift_l or key == Key.shift_r;

        // A lone Shift tap switches between Chinese and English.
        if (is_shift) {
            if (!release) {
                s.shift_armed = mods & (Mod.control | Mod.alt | Mod.super) == 0;
                return false;
            }
            if (s.shift_armed) {
                s.shift_armed = false;
                if (s.isComposing()) try s.commitRaw();
                s.ascii_mode = !s.ascii_mode;
                return true;
            }
            return false;
        }
        if (release) return false;
        s.shift_armed = false;

        if (s.ascii_mode) return false;
        if (mods & (Mod.control | Mod.alt | Mod.super) != 0) {
            // Leave shortcuts to the application, but don't let them act on
            // a half-typed composition.
            return false;
        }

        if (!s.isComposing()) {
            if (key >= 'a' and key <= 'z' and mods & Mod.shift == 0 and mods & Mod.lock == 0) {
                return s.appendInput(@intCast(key));
            }
            if (key < 0x80 and key > 0x20) {
                if (s.punctuation(@intCast(key))) |p| {
                    try s.commit_buf.appendSlice(s.gpa, p);
                    return true;
                }
            }
            return false;
        }

        // Composing.
        switch (key) {
            'a'...'z' => {
                _ = try s.appendInput(@intCast(key));
                return true;
            },
            'A'...'Z' => {
                _ = try s.appendInput(@intCast(key - 'A' + 'a'));
                return true;
            },
            '\'' => {
                _ = try s.appendInput('\'');
                return true;
            },
            Key.backspace => {
                if (s.selections.items.len > 0) {
                    const sel = s.selections.pop().?;
                    _ = sel;
                    s.consumed = if (s.selections.items.len > 0) s.selections.items[s.selections.items.len - 1].input_end else 0;
                } else {
                    s.input_len -= 1;
                }
                if (s.input_len == 0) s.reset() else try s.recompute();
                return true;
            },
            Key.escape => {
                s.reset();
                return true;
            },
            Key.@"return", Key.kp_enter => {
                try s.commitRaw();
                return true;
            },
            ' ' => {
                _ = try s.select(s.pageStart() + s.highlight);
                return true;
            },
            '1'...'9', '0' => {
                const k: usize = if (key == '0') 9 else key - '1';
                if (k < s.pageLen()) _ = try s.select(s.pageStart() + k);
                return true;
            },
            Key.up, Key.left => {
                s.moveHighlight(-1);
                return true;
            },
            Key.down, Key.right, Key.tab => {
                s.moveHighlight(1);
                return true;
            },
            Key.page_up, '-' => {
                _ = s.prevPage();
                return true;
            },
            Key.page_down, '=' => {
                _ = s.nextPage();
                return true;
            },
            else => {
                if (key < 0x80 and key > 0x20) {
                    if (s.punctuation(@intCast(key))) |p| {
                        try s.commitBest();
                        try s.commit_buf.appendSlice(s.gpa, p);
                        return true;
                    }
                }
                // Swallow everything else while composing.
                return true;
            },
        }
    }

    /// Selects a candidate on the current page (0-based).
    pub fn selectOnPage(s: *Session, i: usize) !bool {
        if (i >= s.pageLen()) return false;
        return s.select(s.pageStart() + i);
    }
};
