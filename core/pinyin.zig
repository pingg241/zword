//! Pinyin syllable table and input segmentation.
//!
//! Syllables use plain ASCII with `v` for ü. The table, its lookup map and the
//! initial of each syllable are all built at compile time.

const std = @import("std");

pub const SyllableId = u16;

/// Keep in sync with tools/dictgen/src/main.rs.
const table_src =
    \\a ai an ang ao
    \\ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu
    \\pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu
    \\ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu
    \\fa fan fang fei fen feng fiao fo fou fu
    \\da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo
    \\ta tai tan tang tao te tei teng ti tian tiao tie ting tong tou tu tuan tui tun tuo
    \\na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nun nuo nv nve
    \\la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu luan lun luo lv lve
    \\ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo
    \\ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo
    \\ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo
    \\ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun
    \\qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun
    \\xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun
    \\zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo
    \\cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo
    \\sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo
    \\ra ran rang rao re ren reng ri rong rou ru rua ruan rui run ruo
    \\za zai zan zang zao ze zei zen zeng zi zong zou zu zuan zui zun zuo
    \\ca cai can cang cao ce cen ceng ci cong cou cu cuan cui cun cuo
    \\sa sai san sang sao se sen seng si song sou su suan sui sun suo
    \\ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun
    \\wa wai wan wang wei wen weng wo wu
    \\e ei en eng er o ou
;

fn countSyllables() usize {
    @setEvalBranchQuota(100_000);
    var it = std.mem.tokenizeAny(u8, table_src, " \n");
    var n: usize = 0;
    while (it.next()) |_| n += 1;
    return n;
}

pub const count = countSyllables();

/// All syllables, indexed by `SyllableId`.
pub const syllables: [count][]const u8 = blk: {
    @setEvalBranchQuota(100_000);
    var out: [count][]const u8 = undefined;
    var it = std.mem.tokenizeAny(u8, table_src, " \n");
    var i: usize = 0;
    while (it.next()) |s| : (i += 1) out[i] = s;
    break :blk out;
};

/// Longest syllable in bytes ("chuang", "zhuang", ...).
pub const max_len = blk: {
    var m: usize = 0;
    for (syllables) |s| m = @max(m, s.len);
    break :blk m;
};

const KV = struct { []const u8, SyllableId };

/// Spellings people commonly type for ü syllables.
const aliases = [_]struct { []const u8, []const u8 }{
    .{ "lue", "lve" },
    .{ "nue", "nve" },
};

const map = blk: {
    @setEvalBranchQuota(1_000_000);
    var kvs: [count + aliases.len]KV = undefined;
    for (syllables, 0..) |s, i| kvs[i] = .{ s, @intCast(i) };
    for (aliases, 0..) |a, i| {
        const id = for (syllables, 0..) |s, j| {
            if (std.mem.eql(u8, s, a[1])) break j;
        } else unreachable;
        kvs[count + i] = .{ a[0], @intCast(id) };
    }
    break :blk std.StaticStringMap(SyllableId).initComptime(kvs);
};

/// Returns the id of a complete syllable spelling (aliases included).
pub fn lookup(s: []const u8) ?SyllableId {
    return map.get(s);
}

pub fn spelling(id: SyllableId) []const u8 {
    return syllables[id];
}

/// True if `p` is a proper or full prefix of at least one syllable.
pub fn isPrefix(p: []const u8) bool {
    return prefix_map.get(p) != null;
}

const prefix_map = blk: {
    @setEvalBranchQuota(10_000_000);
    var list: []const KV = &.{};
    for (syllables) |s| {
        for (1..s.len + 1) |n| {
            const p = s[0..n];
            const dup = for (list) |kv| {
                if (std.mem.eql(u8, kv[0], p)) break true;
            } else false;
            if (!dup) list = list ++ [_]KV{.{ p, 0 }};
        }
    }
    break :blk std.StaticStringMap(SyllableId).initComptime(list);
};

/// Consonant initials that may be typed alone as an abbreviation (e.g. "zg" for
/// 中国). Vowel-initial syllables like "a" or "e" are complete on their own.
pub fn isInitial(s: []const u8) bool {
    if (s.len == 1) return std.mem.indexOfScalar(u8, "bpmfdtnlgkhjqxrzcsyw", s[0]) != null;
    if (s.len == 2) return s[1] == 'h' and (s[0] == 'z' or s[0] == 'c' or s[0] == 's');
    return false;
}

pub fn startsWith(id: SyllableId, p: []const u8) bool {
    return std.mem.startsWith(u8, syllables[id], p);
}

/// How a piece of the input relates to syllables.
pub const SegKind = enum(u8) {
    /// A complete syllable.
    full,
    /// An initial standing for any syllable that starts with it ("zg" → 中国).
    abbrev,
    /// The incomplete end of the input ("zhongg" → 中国).
    partial,
    /// Letters no syllable can start with; passed through as text.
    raw,
};

pub const Segment = struct {
    start: u8,
    end: u8,
    kind: SegKind,
    /// Valid when kind == .full.
    id: SyllableId = 0,

    pub fn text(seg: Segment, input: []const u8) []const u8 {
        return input[seg.start..seg.end];
    }

    pub fn matches(seg: Segment, input: []const u8, id: SyllableId) bool {
        return switch (seg.kind) {
            .full => seg.id == id,
            .abbrev, .partial => startsWith(id, seg.text(input)),
            .raw => false,
        };
    }

    /// Extra cost (negative log probability) of reading this piece loosely.
    pub fn penalty(seg: Segment) f32 {
        return switch (seg.kind) {
            .full => 0,
            .partial => 1.5,
            .abbrev => 3.0,
            .raw => 40.0,
        };
    }
};

pub const max_input = 64;
pub const max_segments_per_pos = 8;

/// All ways of cutting `input` (letters and `'` separators only) into
/// segments, as a graph over byte positions. `edges[i]` lists the segments
/// that start at position i; only segments that lie on some path from 0 to the
/// end are kept.
pub const Lattice = struct {
    input: []const u8 = "",
    len: u8 = 0,
    edges: [max_input + 1][max_segments_per_pos]Segment = undefined,
    counts: [max_input + 1]u8 = @splat(0),

    pub fn at(l: *const Lattice, pos: usize) []const Segment {
        return l.edges[pos][0..l.counts[pos]];
    }

    fn push(l: *Lattice, seg: Segment) void {
        const n = l.counts[seg.start];
        if (n == max_segments_per_pos) return;
        l.edges[seg.start][n] = seg;
        l.counts[seg.start] = n + 1;
    }

    /// Builds the lattice. `input` must outlive the lattice and be at most
    /// `max_input` bytes of lowercase letters and apostrophes.
    pub fn build(l: *Lattice, input: []const u8) void {
        std.debug.assert(input.len <= max_input);
        l.* = .{ .input = input, .len = @intCast(input.len) };
        const n = input.len;

        var i: usize = 0;
        while (i < n) : (i += 1) {
            if (input[i] == '\'') {
                // A separator is a free, zero-width step.
                l.push(.{ .start = @intCast(i), .end = @intCast(i + 1), .kind = .raw, .id = sep_id });
                continue;
            }
            // End of the run of letters this position belongs to.
            const run_end = std.mem.indexOfScalarPos(u8, input, i, '\'') orelse n;
            var found_full = false;
            var len: usize = @min(max_len, run_end - i);
            while (len > 0) : (len -= 1) {
                const s = input[i .. i + len];
                if (lookup(s)) |id| {
                    l.push(.{ .start = @intCast(i), .end = @intCast(i + len), .kind = .full, .id = id });
                    found_full = true;
                }
            }
            // The incomplete tail of the run, e.g. "zho" or "zh" at the end.
            const tail = input[i..run_end];
            if (tail.len <= max_len and lookup(tail) == null and isPrefix(tail)) {
                l.push(.{ .start = @intCast(i), .end = @intCast(run_end), .kind = .partial });
            }
            if (!found_full) {
                if (i + 2 <= run_end and isInitial(input[i .. i + 2]) and i + 2 != run_end) {
                    l.push(.{ .start = @intCast(i), .end = @intCast(i + 2), .kind = .abbrev });
                } else if (isInitial(input[i .. i + 1]) and i + 1 != run_end) {
                    l.push(.{ .start = @intCast(i), .end = @intCast(i + 1), .kind = .abbrev });
                }
            }
        }
        l.prune();
        // Anything still unreachable gets a raw one-letter step so every input
        // has at least one reading.
        if (!l.reachable(0)) {
            i = 0;
            while (i < n) : (i += 1) {
                if (l.counts[i] == 0) l.push(.{ .start = @intCast(i), .end = @intCast(i + 1), .kind = .raw });
            }
            l.prune();
        }
    }

    pub const sep_id: SyllableId = std.math.maxInt(SyllableId);

    pub fn isSeparator(seg: Segment) bool {
        return seg.kind == .raw and seg.id == sep_id;
    }

    fn reachable(l: *const Lattice, pos: usize) bool {
        return pos == l.len or l.counts[pos] > 0;
    }

    /// Drops segments that cannot reach the end, walking backwards.
    fn prune(l: *Lattice) void {
        var pos: usize = l.len;
        while (pos > 0) {
            pos -= 1;
            var w: u8 = 0;
            for (l.at(pos)) |seg| {
                if (l.reachable(seg.end)) {
                    l.edges[pos][w] = seg;
                    w += 1;
                }
            }
            l.counts[pos] = w;
        }
    }

    /// The cheapest single cut of the input, for showing the pinyin in the
    /// preedit (e.g. "zhong'guo"). Returns the number of segments written.
    pub fn bestCut(l: *const Lattice, out: []Segment) usize {
        const inf = std.math.inf(f32);
        var cost: [max_input + 1]f32 = @splat(inf);
        var back: [max_input + 1]Segment = undefined;
        cost[0] = 0;
        for (0..l.len) |pos| {
            if (cost[pos] == inf) continue;
            for (l.at(pos)) |seg| {
                // Prefer fewer, longer syllables.
                const c = cost[pos] + seg.penalty() + @as(f32, if (isSeparator(seg)) 0 else 1.0);
                if (c < cost[seg.end]) {
                    cost[seg.end] = c;
                    back[seg.end] = seg;
                }
            }
        }
        if (cost[l.len] == inf) return 0;
        var tmp: [max_input]Segment = undefined;
        var n: usize = 0;
        var pos: usize = l.len;
        while (pos > 0) {
            tmp[n] = back[pos];
            n += 1;
            pos = back[pos].start;
        }
        const m = @min(n, out.len);
        for (0..m) |k| out[k] = tmp[n - 1 - k];
        return m;
    }
};

test "table" {
    try std.testing.expect(count > 400);
    try std.testing.expectEqualStrings("zhuang", spelling(lookup("zhuang").?));
    try std.testing.expectEqual(lookup("lve").?, lookup("lue").?);
    try std.testing.expect(lookup("zh") == null);
    try std.testing.expect(isPrefix("zh"));
    try std.testing.expect(isPrefix("zhon"));
    try std.testing.expect(!isPrefix("zx"));
    // No duplicates.
    for (syllables, 0..) |s, i| try std.testing.expectEqual(@as(SyllableId, @intCast(i)), lookup(s).?);
}

fn cutString(l: *const Lattice, buf: []u8) []const u8 {
    var segs: [max_input]Segment = undefined;
    const n = l.bestCut(&segs);
    var w: usize = 0;
    for (segs[0..n], 0..) |seg, k| {
        if (Lattice.isSeparator(seg)) continue;
        if (k > 0 and w > 0) {
            buf[w] = ' ';
            w += 1;
        }
        const t = seg.text(l.input);
        @memcpy(buf[w .. w + t.len], t);
        w += t.len;
    }
    return buf[0..w];
}

test "segmentation" {
    var l: Lattice = undefined;
    var buf: [256]u8 = undefined;

    l.build("xian");
    try std.testing.expectEqualStrings("xian", cutString(&l, &buf));
    // Both readings are in the lattice.
    var has_xi = false;
    for (l.at(0)) |seg| {
        if (seg.kind == .full and std.mem.eql(u8, seg.text(l.input), "xi")) has_xi = true;
    }
    try std.testing.expect(has_xi);

    l.build("xi'an");
    try std.testing.expectEqualStrings("xi an", cutString(&l, &buf));

    l.build("zhongguoren");
    try std.testing.expectEqualStrings("zhong guo ren", cutString(&l, &buf));

    l.build("zg");
    try std.testing.expectEqualStrings("z g", cutString(&l, &buf));

    l.build("zhongg");
    try std.testing.expectEqualStrings("zhong g", cutString(&l, &buf));

    l.build("vvv");
    try std.testing.expectEqualStrings("v v v", cutString(&l, &buf));

    // Ambiguous input keeps every complete cut: fang'an and fan'gan.
    l.build("fangan");
    var starts: usize = 0;
    for (l.at(0)) |seg| {
        if (seg.kind == .full) starts += 1;
    }
    try std.testing.expect(starts >= 2);
}
