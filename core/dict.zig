//! Binary dictionary: a trie keyed by syllable ids, laid out so the engine
//! can use the file contents directly from a memory map.
//!
//! Layout (little endian, every section 4-byte aligned):
//!   Header
//!   Node[node_count]      breadth first; a node's children are contiguous
//!                         and sorted by syllable id; node 0 is the root
//!   Word[word_count]      grouped per node, cheapest first
//!   Bigram[bigram_count]  sorted by (left, right) text offsets
//!   strings               each text is a length byte followed by UTF-8
//!
//! Costs are negative natural-log probabilities: lower is more likely.

const std = @import("std");
const builtin = @import("builtin");
const pinyin = @import("pinyin.zig");

pub const magic = "ZWORDDIC".*;
pub const version: u32 = 1;

pub const Header = extern struct {
    magic: [8]u8,
    version: u32,
    syllable_count: u32,
    node_count: u32,
    nodes_off: u32,
    word_count: u32,
    words_off: u32,
    bigram_count: u32,
    bigrams_off: u32,
    strings_len: u32,
    strings_off: u32,
    /// Cost given to a word the dictionary does not know.
    unknown_cost: f32,
    reserved: [3]u32,
};

pub const Node = extern struct {
    first_child: u32,
    word_start: u32,
    child_count: u16,
    word_count: u16,
    syllable: u16,
    reserved: u16 = 0,
};

pub const Word = extern struct {
    /// Offset of the text in the string section; equal texts share it.
    text: u32,
    cost: f32,
};

pub const Bigram = extern struct {
    left: u32,
    right: u32,
    /// Replaces the unigram cost of `right` when it follows `left`.
    cost: f32,
};

comptime {
    std.debug.assert(@sizeOf(Header) == 64);
    std.debug.assert(@sizeOf(Node) == 16);
    std.debug.assert(@sizeOf(Word) == 8);
    std.debug.assert(@sizeOf(Bigram) == 12);
    // The file format is little endian and read in place.
    std.debug.assert(builtin.cpu.arch.endian() == .little);
}

pub const max_word_syllables = 8;

pub const Dict = struct {
    header: *const Header,
    nodes: []const Node,
    words: []const Word,
    bigrams: []const Bigram,
    strings: []const u8,

    pub const Error = error{ BadDictionary, UnsupportedVersion };

    /// Validates `bytes` and views it as a dictionary. `bytes` must be 4-byte
    /// aligned and outlive the result.
    pub fn fromBytes(bytes: []align(4) const u8) Error!Dict {
        if (bytes.len < @sizeOf(Header)) return error.BadDictionary;
        const h: *const Header = @ptrCast(bytes.ptr);
        if (!std.mem.eql(u8, &h.magic, &magic)) return error.BadDictionary;
        if (h.version != version) return error.UnsupportedVersion;
        if (h.syllable_count != pinyin.count) return error.UnsupportedVersion;
        const nodes = try section(Node, bytes, h.nodes_off, h.node_count);
        const words = try section(Word, bytes, h.words_off, h.word_count);
        const bigrams = try section(Bigram, bytes, h.bigrams_off, h.bigram_count);
        const strings = try section(u8, bytes, h.strings_off, h.strings_len);
        if (nodes.len == 0) return error.BadDictionary;
        // Check every reference once so lookups need no bounds checks later.
        for (nodes, 0..) |n, i| {
            if (@as(u64, n.first_child) + n.child_count > nodes.len) return error.BadDictionary;
            if (@as(u64, n.word_start) + n.word_count > words.len) return error.BadDictionary;
            if (i > 0 and n.syllable >= pinyin.count) return error.BadDictionary;
        }
        for (words) |w| try checkText(strings, w.text);
        for (bigrams) |b| {
            try checkText(strings, b.left);
            try checkText(strings, b.right);
        }
        return .{ .header = h, .nodes = nodes, .words = words, .bigrams = bigrams, .strings = strings };
    }

    fn section(comptime T: type, bytes: []align(4) const u8, off: u32, n: u32) Error![]const T {
        const size = @as(u64, n) * @sizeOf(T);
        if (off % 4 != 0 or @as(u64, off) + size > bytes.len) return error.BadDictionary;
        const ptr: [*]const T = @ptrCast(@alignCast(bytes.ptr + off));
        return ptr[0..n];
    }

    fn checkText(strings: []const u8, off: u32) Error!void {
        if (off >= strings.len) return error.BadDictionary;
        const len = strings[off];
        if (len == 0 or @as(u64, off) + 1 + len > strings.len) return error.BadDictionary;
    }

    pub fn text(d: Dict, off: u32) []const u8 {
        const len = d.strings[off];
        return d.strings[off + 1 ..][0..len];
    }

    pub fn root(d: Dict) *const Node {
        return &d.nodes[0];
    }

    pub fn children(d: Dict, n: *const Node) []const Node {
        return d.nodes[n.first_child..][0..n.child_count];
    }

    pub fn wordsOf(d: Dict, n: *const Node) []const Word {
        return d.words[n.word_start..][0..n.word_count];
    }

    pub fn findChild(d: Dict, n: *const Node, id: pinyin.SyllableId) ?*const Node {
        const kids = d.children(n);
        var lo: usize = 0;
        var hi: usize = kids.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (kids[mid].syllable < id) lo = mid + 1 else hi = mid;
        }
        if (lo < kids.len and kids[lo].syllable == id) return &kids[lo];
        return null;
    }

    /// Finds the node for an exact syllable sequence.
    pub fn find(d: Dict, ids: []const pinyin.SyllableId) ?*const Node {
        var n = d.root();
        for (ids) |id| n = d.findChild(n, id) orelse return null;
        return n;
    }

    pub fn bigramCost(d: Dict, left: u32, right: u32) ?f32 {
        var lo: usize = 0;
        var hi: usize = d.bigrams.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const b = d.bigrams[mid];
            if (b.left < left or (b.left == left and b.right < right)) lo = mid + 1 else hi = mid;
        }
        if (lo < d.bigrams.len and d.bigrams[lo].left == left and d.bigrams[lo].right == right)
            return d.bigrams[lo].cost;
        return null;
    }

    /// Looks up the string offset of `s`, if the dictionary contains it as a
    /// word under `ids`.
    pub fn textOffset(d: Dict, ids: []const pinyin.SyllableId, s: []const u8) ?u32 {
        const n = d.find(ids) orelse return null;
        for (d.wordsOf(n)) |w| {
            if (std.mem.eql(u8, d.text(w.text), s)) return w.text;
        }
        return null;
    }
};

// ---------------------------------------------------------------------------
// Building (used by tools/dictc and by tests)

pub const Entry = struct {
    syllables: []const pinyin.SyllableId,
    text: []const u8,
    freq: f64,
};

pub const BigramEntry = struct {
    left: []const u8,
    right: []const u8,
    count: f64,
};

pub const BuildOptions = struct {
    /// Weight of the bigram estimate against the unigram one.
    bigram_lambda: f64 = 0.7,
};

fn lessEntry(_: void, a: Entry, b: Entry) bool {
    const n = @min(a.syllables.len, b.syllables.len);
    for (a.syllables[0..n], b.syllables[0..n]) |x, y| {
        if (x != y) return x < y;
    }
    if (a.syllables.len != b.syllables.len) return a.syllables.len < b.syllables.len;
    return a.freq > b.freq;
}

/// Serializes `entries` into the binary format. `entries` is sorted in place.
/// Caller owns the returned buffer.
pub fn build(
    gpa: std.mem.Allocator,
    entries: []Entry,
    bigrams: []const BigramEntry,
    options: BuildOptions,
) ![]align(4) u8 {
    std.mem.sort(Entry, entries, {}, lessEntry);

    var total: f64 = 0;
    for (entries) |e| total += e.freq;
    if (total <= 0) total = 1;
    const unknown_cost: f32 = @floatCast(-@log(0.5 / total));

    // Strings, deduplicated.
    var strings: std.ArrayList(u8) = .empty;
    defer strings.deinit(gpa);
    var text_index: std.StringHashMapUnmanaged(u32) = .empty;
    defer text_index.deinit(gpa);
    // Unigram frequency per text, for bigram estimates.
    var text_freq: std.AutoHashMapUnmanaged(u32, f64) = .empty;
    defer text_freq.deinit(gpa);

    var text_offs = try gpa.alloc(u32, entries.len);
    defer gpa.free(text_offs);
    for (entries, 0..) |e, i| {
        if (e.text.len == 0 or e.text.len > 255) return error.TextTooLong;
        if (e.syllables.len == 0 or e.syllables.len > max_word_syllables) return error.TooManySyllables;
        const gop = try text_index.getOrPut(gpa, e.text);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(strings.items.len);
            try strings.append(gpa, @intCast(e.text.len));
            try strings.appendSlice(gpa, e.text);
        }
        text_offs[i] = gop.value_ptr.*;
        const f = try text_freq.getOrPut(gpa, gop.value_ptr.*);
        if (!f.found_existing) f.value_ptr.* = 0;
        f.value_ptr.* += e.freq;
    }

    // Trie, breadth first. Each queue item is a node whose entries share a
    // prefix of `depth` syllables.
    const Item = struct { lo: usize, hi: usize, depth: usize, node: u32 };
    var nodes: std.ArrayList(Node) = .empty;
    defer nodes.deinit(gpa);
    var words: std.ArrayList(Word) = .empty;
    defer words.deinit(gpa);
    var queue: std.ArrayList(Item) = .empty;
    defer queue.deinit(gpa);

    try nodes.append(gpa, .{ .first_child = 0, .word_start = 0, .child_count = 0, .word_count = 0, .syllable = 0xffff });
    try queue.append(gpa, .{ .lo = 0, .hi = entries.len, .depth = 0, .node = 0 });
    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        const it = queue.items[head];
        var i = it.lo;
        // Entries that end here are this node's words (they sort first).
        const ws = words.items.len;
        while (i < it.hi and entries[i].syllables.len == it.depth) : (i += 1) {
            try words.append(gpa, .{
                .text = text_offs[i],
                .cost = @floatCast(-@log(entries[i].freq / total)),
            });
        }
        // Collapse duplicate texts (e.g. the same word from two sources).
        var w = ws;
        for (ws..words.items.len) |k| {
            const dup = for (words.items[ws..w]) |prev| {
                if (prev.text == words.items[k].text) break true;
            } else false;
            if (!dup) {
                words.items[w] = words.items[k];
                w += 1;
            }
        }
        words.shrinkRetainingCapacity(w);
        std.mem.sort(Word, words.items[ws..], {}, struct {
            fn lt(_: void, a: Word, b: Word) bool {
                return a.cost < b.cost;
            }
        }.lt);
        if (w - ws > std.math.maxInt(u16)) return error.TooManyWords;

        const first_child: u32 = @intCast(nodes.items.len);
        var child_count: usize = 0;
        while (i < it.hi) {
            const id = entries[i].syllables[it.depth];
            var j = i;
            while (j < it.hi and entries[j].syllables[it.depth] == id) j += 1;
            try nodes.append(gpa, .{ .first_child = 0, .word_start = 0, .child_count = 0, .word_count = 0, .syllable = id });
            try queue.append(gpa, .{ .lo = i, .hi = j, .depth = it.depth + 1, .node = @intCast(nodes.items.len - 1) });
            child_count += 1;
            i = j;
        }
        const n = &nodes.items[it.node];
        n.first_child = first_child;
        n.child_count = @intCast(child_count);
        n.word_start = @intCast(ws);
        n.word_count = @intCast(w - ws);
    }

    // Bigrams: interpolate P(right | left) with P(right).
    var bis: std.ArrayList(Bigram) = .empty;
    defer bis.deinit(gpa);
    for (bigrams) |b| {
        const l = text_index.get(b.left) orelse continue;
        const r = text_index.get(b.right) orelse continue;
        const lf = text_freq.get(l) orelse continue;
        const rf = text_freq.get(r) orelse continue;
        const p_bi = @min(1.0, b.count / lf);
        const p = options.bigram_lambda * p_bi + (1 - options.bigram_lambda) * (rf / total);
        try bis.append(gpa, .{ .left = l, .right = r, .cost = @floatCast(-@log(p)) });
    }
    std.mem.sort(Bigram, bis.items, {}, struct {
        fn lt(_: void, a: Bigram, b: Bigram) bool {
            return a.left < b.left or (a.left == b.left and a.right < b.right);
        }
    }.lt);

    // Assemble.
    const align4 = struct {
        fn f(x: usize) usize {
            return (x + 3) & ~@as(usize, 3);
        }
    }.f;
    const nodes_off = @sizeOf(Header);
    const words_off = align4(nodes_off + nodes.items.len * @sizeOf(Node));
    const bigrams_off = align4(words_off + words.items.len * @sizeOf(Word));
    const strings_off = align4(bigrams_off + bis.items.len * @sizeOf(Bigram));
    const size = align4(strings_off + strings.items.len);
    if (size > std.math.maxInt(u32)) return error.DictionaryTooLarge;

    const out = try gpa.alignedAlloc(u8, .@"4", size);
    @memset(out, 0);
    const h: Header = .{
        .magic = magic,
        .version = version,
        .syllable_count = pinyin.count,
        .node_count = @intCast(nodes.items.len),
        .nodes_off = nodes_off,
        .word_count = @intCast(words.items.len),
        .words_off = @intCast(words_off),
        .bigram_count = @intCast(bis.items.len),
        .bigrams_off = @intCast(bigrams_off),
        .strings_len = @intCast(strings.items.len),
        .strings_off = @intCast(strings_off),
        .unknown_cost = unknown_cost,
        .reserved = .{ 0, 0, 0 },
    };
    @memcpy(out[0..@sizeOf(Header)], std.mem.asBytes(&h));
    @memcpy(out[nodes_off..][0 .. nodes.items.len * @sizeOf(Node)], std.mem.sliceAsBytes(nodes.items));
    @memcpy(out[words_off..][0 .. words.items.len * @sizeOf(Word)], std.mem.sliceAsBytes(words.items));
    @memcpy(out[bigrams_off..][0 .. bis.items.len * @sizeOf(Bigram)], std.mem.sliceAsBytes(bis.items));
    @memcpy(out[strings_off..][0..strings.items.len], strings.items);
    return out;
}

/// Parses one source line `text<TAB>syl syl ...<TAB>freq`. Returns null for
/// comments, blank lines and entries with unknown syllables.
pub fn parseSourceLine(line: []const u8, ids_buf: []pinyin.SyllableId) ?Entry {
    const trimmed = std.mem.trimEnd(u8, line, "\r");
    if (trimmed.len == 0 or trimmed[0] == '#') return null;
    var cols = std.mem.splitScalar(u8, trimmed, '\t');
    const text = cols.next() orelse return null;
    const py = cols.next() orelse return null;
    const freq_s = cols.next() orelse "1";
    const freq = std.fmt.parseFloat(f64, freq_s) catch return null;
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, py, " '");
    while (it.next()) |s| {
        if (n == ids_buf.len) return null;
        ids_buf[n] = pinyin.lookup(s) orelse return null;
        n += 1;
    }
    if (n == 0 or text.len == 0 or text.len > 255 or freq <= 0) return null;
    return .{ .syllables = ids_buf[0..n], .text = text, .freq = freq };
}

/// Builds a dictionary from source text (the format dictgen writes). Used by
/// tests and small tools; tools/dictc streams large inputs itself.
pub fn buildFromSource(gpa: std.mem.Allocator, src: []const u8) ![]align(4) u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var entries: std.ArrayList(Entry) = .empty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |line| {
        var buf: [max_word_syllables]pinyin.SyllableId = undefined;
        const e = parseSourceLine(line, &buf) orelse continue;
        try entries.append(a, .{ .syllables = try a.dupe(pinyin.SyllableId, e.syllables), .text = e.text, .freq = e.freq });
    }
    return build(gpa, entries.items, &.{}, .{});
}

test "build and look up" {
    const gpa = std.testing.allocator;
    const src = "# comment\n" ++
        "中国\tzhong guo\t100\n" ++
        "中\tzhong\t500\n" ++
        "种\tzhong\t200\n" ++
        "重\tzhong\t150\n" ++
        "西安\txi an\t30\n" ++
        "先\txian\t80\n" ++
        "钟\tzhong\t10\n" ++
        "中国\tzhong guo\t5\n" ++
        "bad\tzzz\t1\n";
    const bytes = try buildFromSource(gpa, src);
    defer gpa.free(bytes);
    const d = try Dict.fromBytes(bytes);

    const zhong = d.find(&.{pinyin.lookup("zhong").?}).?;
    const ws = d.wordsOf(zhong);
    try std.testing.expectEqual(@as(usize, 4), ws.len);
    try std.testing.expectEqualStrings("中", d.text(ws[0].text));
    try std.testing.expectEqualStrings("钟", d.text(ws[3].text));
    try std.testing.expect(ws[0].cost < ws[1].cost);

    const zg = d.find(&.{ pinyin.lookup("zhong").?, pinyin.lookup("guo").? }).?;
    try std.testing.expectEqual(@as(usize, 1), d.wordsOf(zg).len);
    try std.testing.expect(d.find(&.{pinyin.lookup("guo").?}) == null);

    // Children are sorted for binary search.
    const kids = d.children(d.root());
    for (kids[1..], kids[0 .. kids.len - 1]) |b, a| try std.testing.expect(a.syllable < b.syllable);
}

test "bigrams" {
    const gpa = std.testing.allocator;
    var e = [_]Entry{
        .{ .syllables = &.{pinyin.lookup("wo").?}, .text = "我", .freq = 100 },
        .{ .syllables = &.{pinyin.lookup("men").?}, .text = "们", .freq = 50 },
        .{ .syllables = &.{pinyin.lookup("men").?}, .text = "门", .freq = 60 },
    };
    const bytes = try build(gpa, &e, &.{.{ .left = "我", .right = "们", .count = 40 }}, .{});
    defer gpa.free(bytes);
    const d = try Dict.fromBytes(bytes);
    const wo = d.textOffset(&.{pinyin.lookup("wo").?}, "我").?;
    const men = d.textOffset(&.{pinyin.lookup("men").?}, "们").?;
    const men2 = d.textOffset(&.{pinyin.lookup("men").?}, "门").?;
    const c = d.bigramCost(wo, men).?;
    try std.testing.expect(d.bigramCost(wo, men2) == null);
    // 们 after 我 beats 门's unigram cost.
    const door = for (d.wordsOf(d.find(&.{pinyin.lookup("men").?}).?)) |w| {
        if (w.text == men2) break w.cost;
    } else unreachable;
    try std.testing.expect(c < door);
}

test "rejects garbage" {
    var junk: [128]u8 align(4) = @splat(0);
    try std.testing.expectError(error.BadDictionary, Dict.fromBytes(&junk));
}
