//! Turns typed pinyin into ranked candidates.
//!
//! 1. The input is cut into a lattice of syllable segments (pinyin.zig).
//! 2. Every path through the system and user tries that follows the lattice
//!    yields a word match spanning [start, end) of the input.
//! 3. A beam Viterbi search over the matches finds the cheapest sentence,
//!    using bigram costs where the dictionary or the user's history has them.
//! 4. Candidates are the sentence followed by the words that start at the
//!    beginning of the input, longest first, then cheapest first.

const std = @import("std");
const pinyin = @import("pinyin.zig");
const dict_mod = @import("dict.zig");
const Engine = @import("engine.zig").Engine;
const UserDb = @import("userdb.zig").UserDb;

const SyllableId = pinyin.SyllableId;
const Lattice = pinyin.Lattice;
const Segment = pinyin.Segment;

/// Cost of a word the user taught us that the system dictionary lacks, before
/// the bonus for how often it was chosen.
pub const user_base_cost: f32 = 12.0;
/// Bonus for a word chosen once, plus more per e-fold of later choices.
pub const user_first_bonus: f32 = 4.0;
pub const user_alpha: f32 = 2.0;
/// Bonus per e-fold of times a word pair was typed in a row.
pub const user_bigram_beta: f32 = 2.0;
/// Cost of passing letters through untranslated.
pub const raw_cost: f32 = 40.0;
/// Words costlier than this (about 20 occurrences in the corpus behind the
/// dictionary) are listed after common words.
pub const rare_cost: f32 = 15.0;

const none: u32 = std.math.maxInt(u32);
const beam = 4;
const words_first_pos = 512;
const words_other_pos = 4;
const max_visits = 50_000;
pub const max_candidates = 300;

pub const Span = struct {
    start: u32 = 0,
    len: u32 = 0,

    pub fn of(comptime T: type, list: []const T, s: Span) []const T {
        return list[s.start..][0..s.len];
    }
};

pub const Match = struct {
    start: u8,
    end: u8,
    text: Span,
    ids: Span,
    /// Word cost without the segment penalty.
    word_cost: f32,
    penalty: f32,
    /// Offset of the text in the system dictionary, for bigrams.
    sys_text: u32 = none,
    raw: bool = false,

    pub fn cost(m: Match) f32 {
        return m.word_cost + m.penalty;
    }
};

pub const CandidateKind = enum(u8) { sentence, word, raw };

pub const Candidate = struct {
    kind: CandidateKind,
    text: Span,
    /// Input position the candidate consumes up to.
    end: u8,
    cost: f32,
    /// Indices into `matches`, in order (one for a word).
    parts: Span,
};

pub const Ranker = struct {
    gpa: std.mem.Allocator,
    lattice: Lattice = .{},
    strings: std.ArrayList(u8) = .empty,
    ids: std.ArrayList(SyllableId) = .empty,
    matches: std.ArrayList(Match) = .empty,
    /// Match indices grouped by start position (see `by_start_off`).
    by_start: std.ArrayList(u32) = .empty,
    by_start_off: [pinyin.max_input + 2]u32 = undefined,
    path_parts: std.ArrayList(u32) = .empty,
    candidates: std.ArrayList(Candidate) = .empty,
    /// The cheapest sentence, as match indices.
    best: Span = .{},
    visits: usize = 0,

    pub fn init(gpa: std.mem.Allocator) Ranker {
        return .{ .gpa = gpa };
    }

    pub fn deinit(r: *Ranker) void {
        r.strings.deinit(r.gpa);
        r.ids.deinit(r.gpa);
        r.matches.deinit(r.gpa);
        r.by_start.deinit(r.gpa);
        r.path_parts.deinit(r.gpa);
        r.candidates.deinit(r.gpa);
    }

    pub fn str(r: *const Ranker, s: Span) []const u8 {
        return Span.of(u8, r.strings.items, s);
    }

    pub fn idsOf(r: *const Ranker, s: Span) []const SyllableId {
        return Span.of(SyllableId, r.ids.items, s);
    }

    pub fn partsOf(r: *const Ranker, c: Candidate) []const u32 {
        return Span.of(u32, r.path_parts.items, c.parts);
    }

    fn addString(r: *Ranker, s: []const u8) !Span {
        const start: u32 = @intCast(r.strings.items.len);
        try r.strings.appendSlice(r.gpa, s);
        return .{ .start = start, .len = @intCast(s.len) };
    }

    fn addIds(r: *Ranker, s: []const SyllableId) !Span {
        const start: u32 = @intCast(r.ids.items.len);
        try r.ids.appendSlice(r.gpa, s);
        return .{ .start = start, .len = @intCast(s.len) };
    }

    fn reset(r: *Ranker) void {
        r.strings.clearRetainingCapacity();
        r.ids.clearRetainingCapacity();
        r.matches.clearRetainingCapacity();
        r.by_start.clearRetainingCapacity();
        r.path_parts.clearRetainingCapacity();
        r.candidates.clearRetainingCapacity();
        r.best = .{};
        r.visits = 0;
    }

    /// Computes candidates for `input` (lowercase letters and apostrophes,
    /// at most `pinyin.max_input` bytes). `context` is the text committed just
    /// before, used for the user's word-pair history.
    pub fn compute(r: *Ranker, engine: *Engine, input: []const u8, context: []const u8) !void {
        r.reset();
        r.lattice.build(input);
        if (input.len == 0) return;

        engine.lock.lock();
        defer engine.lock.unlock();

        const d = engine.dict;
        const user = &engine.user;
        for (0..input.len) |p| {
            if (input[p] == '\'') continue;
            const first_user = r.matches.items.len;
            var path: [dict_mod.max_word_syllables]SyllableId = undefined;
            try r.dfsSystem(d, d.root(), @intCast(p), @intCast(p), 0, 0, &path);
            const first_user_only = r.matches.items.len;
            if (user.word_count > 0) {
                try r.dfsUser(user, user.root(), @intCast(p), @intCast(p), 0, 0, &path);
                r.mergeUser(first_user, first_user_only);
            }
        }
        try r.addRawEdges();
        try r.groupByStart();
        try r.viterbi(d, user, context);
        try r.buildCandidates();
    }

    fn dfsSystem(
        r: *Ranker,
        d: dict_mod.Dict,
        node: *const dict_mod.Node,
        start: u8,
        pos: u8,
        depth: usize,
        pen: f32,
        path: *[dict_mod.max_word_syllables]SyllableId,
    ) !void {
        for (r.lattice.at(pos)) |seg| {
            if (Lattice.isSeparator(seg)) {
                if (depth > 0) try r.dfsSystem(d, node, start, seg.end, depth, pen, path);
                continue;
            }
            if (seg.kind == .raw or depth == path.len) continue;
            if (seg.kind == .full) {
                if (d.findChild(node, seg.id)) |child| try r.visitSystem(d, child, start, seg, depth, pen, path);
            } else {
                const t = seg.text(r.lattice.input);
                for (d.children(node)) |*child| {
                    if (pinyin.startsWith(child.syllable, t)) try r.visitSystem(d, child, start, seg, depth, pen, path);
                }
            }
        }
    }

    fn visitSystem(
        r: *Ranker,
        d: dict_mod.Dict,
        child: *const dict_mod.Node,
        start: u8,
        seg: Segment,
        depth: usize,
        pen: f32,
        path: *[dict_mod.max_word_syllables]SyllableId,
    ) std.mem.Allocator.Error!void {
        r.visits += 1;
        if (r.visits > max_visits) return;
        path[depth] = child.syllable;
        const p = pen + seg.penalty();
        if (child.word_count > 0) {
            const limit: usize = if (start == 0) words_first_pos else words_other_pos;
            const ws = d.wordsOf(child);
            const ids = try r.addIds(path[0 .. depth + 1]);
            for (ws[0..@min(ws.len, limit)]) |w| {
                try r.matches.append(r.gpa, .{
                    .start = start,
                    .end = seg.end,
                    .text = try r.addString(d.text(w.text)),
                    .ids = ids,
                    .word_cost = w.cost,
                    .penalty = p,
                    .sys_text = w.text,
                });
            }
        }
        if (child.child_count > 0) try r.dfsSystem(d, child, start, seg.end, depth + 1, p, path);
    }

    fn dfsUser(
        r: *Ranker,
        user: *const UserDb,
        node: u32,
        start: u8,
        pos: u8,
        depth: usize,
        pen: f32,
        path: *[dict_mod.max_word_syllables]SyllableId,
    ) !void {
        for (r.lattice.at(pos)) |seg| {
            if (Lattice.isSeparator(seg)) {
                if (depth > 0) try r.dfsUser(user, node, start, seg.end, depth, pen, path);
                continue;
            }
            if (seg.kind == .raw or depth == path.len) continue;
            const t = seg.text(r.lattice.input);
            for (user.node(node).children.items) |c| {
                const syl = user.node(c).syllable;
                const ok = if (seg.kind == .full) syl == seg.id else pinyin.startsWith(syl, t);
                if (!ok) continue;
                r.visits += 1;
                if (r.visits > max_visits) return;
                path[depth] = syl;
                const p = pen + seg.penalty();
                const words = user.node(c).words.items;
                if (words.len > 0) {
                    const ids = try r.addIds(path[0 .. depth + 1]);
                    for (words) |w| {
                        try r.matches.append(r.gpa, .{
                            .start = start,
                            .end = seg.end,
                            .text = try r.addString(w.text),
                            .ids = ids,
                            .word_cost = userCost(user_base_cost, w.count),
                            .penalty = p,
                        });
                    }
                }
                try r.dfsUser(user, c, start, seg.end, depth + 1, p, path);
            }
        }
    }

    fn userCost(base: f32, count: u32) f32 {
        if (count == 0) return base;
        return base - user_first_bonus - user_alpha * @log(@as(f32, @floatFromInt(count)));
    }

    /// Folds user matches into equal system matches (same span, syllables
    /// and text), boosting them; user-only words stay as their own matches.
    fn mergeUser(r: *Ranker, sys_lo: usize, user_lo: usize) void {
        var w = user_lo;
        var i = user_lo;
        while (i < r.matches.items.len) : (i += 1) {
            const um = r.matches.items[i];
            const ut = r.str(um.text);
            const uids = r.idsOf(um.ids);
            var merged = false;
            for (r.matches.items[sys_lo..user_lo]) |*sm| {
                if (sm.end != um.end or sm.text.len != um.text.len) continue;
                if (!std.mem.eql(u8, r.str(sm.text), ut)) continue;
                if (!std.mem.eql(SyllableId, r.idsOf(sm.ids), uids)) continue;
                // um.word_cost encodes the count; apply the same bonus to the
                // system cost (capped at the user base).
                const bonus = user_base_cost - um.word_cost;
                sm.word_cost = @min(sm.word_cost, user_base_cost) - bonus;
                merged = true;
            }
            if (!merged) {
                r.matches.items[w] = um;
                w += 1;
            }
        }
        r.matches.shrinkRetainingCapacity(w);
    }

    /// Every segment can also be passed through as its letters, so a
    /// sentence always exists.
    fn addRawEdges(r: *Ranker) !void {
        const input = r.lattice.input;
        for (0..input.len) |p| {
            for (r.lattice.at(p)) |seg| {
                if (Lattice.isSeparator(seg)) continue;
                try r.matches.append(r.gpa, .{
                    .start = seg.start,
                    .end = seg.end,
                    .text = try r.addString(seg.text(input)),
                    .ids = .{},
                    .word_cost = raw_cost,
                    .penalty = 0,
                    .raw = true,
                });
            }
        }
    }

    fn groupByStart(r: *Ranker) !void {
        const n = r.lattice.len;
        var counts: [pinyin.max_input + 2]u32 = @splat(0);
        for (r.matches.items) |m| counts[m.start + 1] += 1;
        r.by_start_off[0] = 0;
        for (1..n + 2) |i| r.by_start_off[i] = r.by_start_off[i - 1] + counts[i];
        try r.by_start.resize(r.gpa, r.matches.items.len);
        var fill: [pinyin.max_input + 1]u32 = undefined;
        @memcpy(fill[0 .. n + 1], r.by_start_off[0 .. n + 1]);
        for (r.matches.items, 0..) |m, i| {
            r.by_start.items[fill[m.start]] = @intCast(i);
            fill[m.start] += 1;
        }
    }

    pub fn startingAt(r: *const Ranker, pos: usize) []const u32 {
        return r.by_start.items[r.by_start_off[pos]..r.by_start_off[pos + 1]];
    }

    const State = struct {
        cost: f32 = std.math.inf(f32),
        /// Match taken to reach this state (none at the start or after a
        /// separator).
        edge: u32 = none,
        /// Last real word, for bigrams.
        last: u32 = none,
        prev_pos: u8 = 0,
        prev_k: u8 = 0,
    };

    fn insertState(states: *[beam]State, s: State) void {
        // Keep distinct last words; replace a worse state with the same one.
        for (states) |*existing| {
            if (existing.cost != std.math.inf(f32) and existing.last == s.last) {
                if (s.cost < existing.cost) existing.* = s;
                std.mem.sort(State, states, {}, stateLess);
                return;
            }
        }
        if (s.cost >= states[beam - 1].cost) return;
        states[beam - 1] = s;
        std.mem.sort(State, states, {}, stateLess);
    }

    fn stateLess(_: void, a: State, b: State) bool {
        return a.cost < b.cost;
    }

    fn transition(r: *const Ranker, d: dict_mod.Dict, user: *const UserDb, prev: u32, context: []const u8, m: Match) f32 {
        var c = m.cost();
        if (m.raw) return c;
        const prev_text: []const u8 = if (prev != none) r.str(r.matches.items[prev].text) else context;
        if (prev != none) {
            const pm = r.matches.items[prev];
            if (pm.sys_text != none and m.sys_text != none) {
                if (d.bigramCost(pm.sys_text, m.sys_text)) |bc| c = @min(c, bc + m.penalty);
            }
        }
        if (prev_text.len > 0 and user.bigrams.count() > 0) {
            const n = user.bigramCount(prev_text, r.str(m.text));
            if (n > 0) c -= user_bigram_beta * @log(1.0 + @as(f32, @floatFromInt(n)));
        }
        return c;
    }

    fn viterbi(r: *Ranker, d: dict_mod.Dict, user: *const UserDb, context: []const u8) !void {
        const n = r.lattice.len;
        var states: [pinyin.max_input + 1][beam]State = undefined;
        for (states[0 .. n + 1]) |*s| s.* = @splat(.{});
        states[0][0] = .{ .cost = 0 };

        for (0..n) |pos| {
            for (states[pos], 0..) |st, k| {
                if (st.cost == std.math.inf(f32)) continue;
                for (r.lattice.at(pos)) |seg| {
                    if (!Lattice.isSeparator(seg)) continue;
                    insertState(&states[seg.end], .{ .cost = st.cost, .last = st.last, .prev_pos = @intCast(pos), .prev_k = @intCast(k) });
                }
                for (r.startingAt(pos)) |mi| {
                    const m = r.matches.items[mi];
                    const c = st.cost + r.transition(d, user, st.last, context, m);
                    insertState(&states[m.end], .{ .cost = c, .edge = mi, .last = mi, .prev_pos = @intCast(pos), .prev_k = @intCast(k) });
                }
            }
        }
        if (states[n][0].cost == std.math.inf(f32)) return;

        // Walk back, then reverse into path_parts.
        const start: u32 = @intCast(r.path_parts.items.len);
        var pos: usize = n;
        var k: usize = 0;
        while (pos > 0) {
            const st = states[pos][k];
            if (st.edge != none) try r.path_parts.append(r.gpa, st.edge);
            pos = st.prev_pos;
            k = st.prev_k;
        }
        std.mem.reverse(u32, r.path_parts.items[start..]);
        r.best = .{ .start = start, .len = @intCast(r.path_parts.items.len - start) };
    }

    /// Rare multi-syllable words (mostly entries only the phrase lists
    /// know) go after the common words instead of ahead of them by length.
    fn isRare(r: *const Ranker, m: Match) bool {
        return m.ids.len > 1 and m.cost() > rare_cost and r.lattice.len > 0;
    }

    fn containsText(r: *const Ranker, t: []const u8) bool {
        for (r.candidates.items) |c| {
            if (std.mem.eql(u8, r.str(c.text), t)) return true;
        }
        return false;
    }

    fn buildCandidates(r: *Ranker) !void {
        const n = r.lattice.len;
        const path = Span.of(u32, r.path_parts.items, r.best);
        var sentence_raw = false;
        var cost: f32 = 0;
        for (path) |mi| {
            sentence_raw = sentence_raw or r.matches.items[mi].raw;
            cost += r.matches.items[mi].cost();
        }
        if (path.len >= 2 and !sentence_raw) {
            const s: u32 = @intCast(r.strings.items.len);
            for (path) |mi| try r.strings.appendSlice(r.gpa, r.str(r.matches.items[mi].text));
            try r.candidates.append(r.gpa, .{
                .kind = .sentence,
                .text = .{ .start = s, .len = @intCast(r.strings.items.len - s) },
                .end = n,
                .cost = cost,
                .parts = r.best,
            });
        }

        // Words starting at 0: longest first, then cheapest.
        const first = r.startingAt(0);
        const order = try r.gpa.dupe(u32, first);
        defer r.gpa.free(order);
        std.mem.sort(u32, order, r, struct {
            fn lt(self: *const Ranker, a: u32, b: u32) bool {
                const ma = self.matches.items[a];
                const mb = self.matches.items[b];
                if (ma.raw != mb.raw) return mb.raw;
                const ja = isRare(self, ma);
                const jb = isRare(self, mb);
                if (ja != jb) return jb;
                if (ma.end != mb.end) return ma.end > mb.end;
                return ma.cost() < mb.cost();
            }
        }.lt);
        for (order) |mi| {
            if (r.candidates.items.len >= max_candidates) break;
            const m = r.matches.items[mi];
            if (m.raw) continue;
            if (r.containsText(r.str(m.text))) continue;
            const ps: u32 = @intCast(r.path_parts.items.len);
            try r.path_parts.append(r.gpa, mi);
            try r.candidates.append(r.gpa, .{
                .kind = .word,
                .text = m.text,
                .end = m.end,
                .cost = m.cost(),
                .parts = .{ .start = ps, .len = 1 },
            });
        }

        if (r.candidates.items.len == 0) {
            // Nothing matched: offer the letters themselves.
            const ps: u32 = @intCast(r.path_parts.items.len);
            for (path) |mi| try r.path_parts.append(r.gpa, mi);
            const s: u32 = @intCast(r.strings.items.len);
            for (r.lattice.input) |ch| {
                if (ch != '\'') try r.strings.append(r.gpa, ch);
            }
            try r.candidates.append(r.gpa, .{
                .kind = .raw,
                .text = .{ .start = s, .len = @intCast(r.strings.items.len - s) },
                .end = n,
                .cost = raw_cost,
                .parts = .{ .start = ps, .len = @intCast(path.len) },
            });
        }
    }

    /// The segments of the best sentence, for showing the pinyin in the
    /// preedit (e.g. "zhong'guo'ren"). Falls back to the lattice's best cut.
    pub fn preeditCut(r: *const Ranker, out: []Segment) usize {
        const path = Span.of(u32, r.path_parts.items, r.best);
        if (path.len == 0) return r.lattice.bestCut(out);
        // Re-derive per-syllable segments: walk the lattice between each
        // match's start and end following its syllables.
        var n: usize = 0;
        for (path) |mi| {
            const m = r.matches.items[mi];
            if (m.raw) {
                if (n < out.len) {
                    out[n] = .{ .start = m.start, .end = m.end, .kind = .raw };
                    n += 1;
                }
                continue;
            }
            n += r.cutMatch(m, out[n..]);
        }
        return n;
    }

    fn cutMatch(r: *const Ranker, m: Match, out: []Segment) usize {
        const ids = r.idsOf(m.ids);
        var segs: [dict_mod.max_word_syllables * 2]Segment = undefined;
        if (r.findCut(m.start, m.end, ids, &segs, 0)) |count| {
            const c = @min(count, out.len);
            @memcpy(out[0..c], segs[0..c]);
            return c;
        }
        if (out.len == 0) return 0;
        out[0] = .{ .start = m.start, .end = m.end, .kind = .raw };
        return 1;
    }

    fn findCut(r: *const Ranker, pos: u8, end: u8, ids: []const SyllableId, out: []Segment, n: usize) ?usize {
        if (ids.len == 0) return if (pos == end) n else null;
        if (n >= out.len) return null;
        for (r.lattice.at(pos)) |seg| {
            if (seg.end > end) continue;
            if (Lattice.isSeparator(seg)) {
                out[n] = seg;
                if (r.findCut(seg.end, end, ids, out, n + 1)) |c| return c;
                continue;
            }
            if (!seg.matches(r.lattice.input, ids[0])) continue;
            out[n] = seg;
            if (r.findCut(seg.end, end, ids[1..], out, n + 1)) |c| return c;
        }
        return null;
    }
};
