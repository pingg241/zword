//! Behaviour tests for the session state machine, on a small in-memory
//! dictionary. The full dictionary is exercised by `zig build test-dict`.

const std = @import("std");
const dict = @import("dict.zig");
const Engine = @import("engine.zig").Engine;
const session = @import("session.zig");
const Session = session.Session;
const Key = session.Key;
const Mod = session.Mod;

const testing = std.testing;

const src = "中国\tzhong guo\t2000\n" ++
    "中\tzhong\t5000\n" ++
    "种\tzhong\t2000\n" ++
    "重\tzhong\t1500\n" ++
    "国\tguo\t3000\n" ++
    "过\tguo\t4000\n" ++
    "人\tren\t6000\n" ++
    "中国人\tzhong guo ren\t500\n" ++
    "人民\tren min\t1800\n" ++
    "民\tmin\t900\n" ++
    "西安\txi an\t300\n" ++
    "先\txian\t3000\n" ++
    "西\txi\t1000\n" ++
    "安\tan\t1000\n" ++
    "你\tni\t9000\n" ++
    "好\thao\t8000\n" ++
    "你好\tni hao\t3000\n" ++
    "吗\tma\t5000\n" ++
    "妈\tma\t1000\n" ++
    "在\tzai\t8000\n" ++
    "略\tlve\t100\n" ++
    "方案\tfang an\t800\n" ++
    "反感\tfan gan\t200\n";

const Fixture = struct {
    bytes: []align(4) u8,
    engine: *Engine,
    s: Session,

    fn init() !*Fixture {
        const f = try testing.allocator.create(Fixture);
        f.bytes = try dict.buildFromSource(testing.allocator, src);
        f.engine = try Engine.openBytes(testing.allocator, f.bytes);
        f.s = Session.init(testing.allocator, f.engine);
        return f;
    }

    fn deinit(f: *Fixture) void {
        f.s.deinit();
        f.engine.close();
        testing.allocator.free(f.bytes);
        testing.allocator.destroy(f);
    }

    fn typeStr(f: *Fixture, keys: []const u8) !void {
        for (keys) |k| _ = try f.s.processKey(k, 0);
    }

    fn key(f: *Fixture, k: u32) !bool {
        return f.s.processKey(k, 0);
    }

    fn commit(f: *Fixture) ![]const u8 {
        return f.s.takeCommit();
    }

    fn cand(f: *Fixture, i: usize) []const u8 {
        return f.s.candidateText(i);
    }
};

test "word input" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.typeStr("zhongguo");
    try testing.expect(f.s.isComposing());
    try testing.expectEqualStrings("zhong'guo", f.s.preedit());
    try testing.expectEqualStrings("中国", f.cand(0));
    _ = try f.key(' ');
    try testing.expectEqualStrings("中国", try f.commit());
    try testing.expect(!f.s.isComposing());
}

test "sentence and partial selection" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.typeStr("nihaoma");
    try testing.expectEqualStrings("你好吗", f.cand(0));
    try testing.expectEqualStrings("ni'hao'ma", f.s.preedit());

    // Pick 你好 (a word covering the first part), then 妈.
    var idx: ?usize = null;
    for (0..f.s.candidateCount()) |i| {
        if (std.mem.eql(u8, f.cand(i), "你好")) idx = i;
    }
    try testing.expect(!try f.s.select(idx.?));
    try testing.expectEqualStrings("你好ma", f.s.preedit());
    try testing.expectEqualStrings("吗", f.cand(0));
    try testing.expectEqualStrings("妈", f.cand(1));
    try testing.expect(try f.s.select(1));
    try testing.expectEqualStrings("你好妈", try f.commit());

    // The pick is learned: next time 你好妈 comes first.
    try f.typeStr("nihaoma");
    try testing.expectEqualStrings("你好妈", f.cand(0));
    _ = try f.key(Key.escape);
    try testing.expectEqual(@as(usize, 0), (try f.commit()).len);
}

test "backspace undoes a selection" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.typeStr("nihaoma");
    _ = try f.key('2'); // 你好
    try testing.expectEqualStrings("你好ma", f.s.preedit());
    _ = try f.key(Key.backspace);
    try testing.expectEqualStrings("ni'hao'ma", f.s.preedit());
    _ = try f.key(Key.backspace);
    try testing.expectEqualStrings("ni'hao'm", f.s.preedit());
    for (0..6) |_| _ = try f.key(Key.backspace);
    try testing.expect(!f.s.isComposing());
    try testing.expect(!try f.key(Key.backspace));
}

test "ambiguous syllables" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.typeStr("xian");
    try testing.expectEqualStrings("先", f.cand(0));
    var has = false;
    for (0..f.s.candidateCount()) |i| has = has or std.mem.eql(u8, f.cand(i), "西安");
    try testing.expect(has);
    _ = try f.key(Key.escape);

    try f.typeStr("xi'an");
    try testing.expectEqualStrings("西安", f.cand(0));
    try testing.expectEqualStrings("xi'an", f.s.preedit());
    _ = try f.key(Key.escape);

    try f.typeStr("fangan");
    try testing.expectEqualStrings("方案", f.cand(0));
}

test "abbreviations and incomplete input" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.typeStr("zg");
    try testing.expectEqualStrings("中国", f.cand(0));
    _ = try f.key(Key.escape);
    try f.typeStr("zhongg");
    try testing.expectEqualStrings("中国", f.cand(0));
    _ = try f.key(Key.escape);
    try f.typeStr("lue");
    try testing.expectEqualStrings("略", f.cand(0));
}

test "enter commits letters, punctuation commits best" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.typeStr("ni'hao");
    _ = try f.key(Key.@"return");
    try testing.expectEqualStrings("nihao", try f.commit());

    try f.typeStr("nihao");
    _ = try f.key(',');
    try testing.expectEqualStrings("你好，", try f.commit());

    // Punctuation alone is converted.
    try testing.expect(try f.key('.'));
    try testing.expectEqualStrings("。", try f.commit());
    try testing.expect(try f.key('"'));
    try testing.expect(try f.key('"'));
    try testing.expectEqualStrings("“”", try f.commit());
    // Digits pass through when not composing.
    try testing.expect(!try f.key('1'));
}

test "shift toggles english mode" {
    const f = try Fixture.init();
    defer f.deinit();
    _ = try f.s.processKey(Key.shift_l, 0);
    try testing.expect(try f.s.processKey(Key.shift_l, Mod.release));
    try testing.expect(f.s.ascii_mode);
    try testing.expect(!try f.key('n'));
    // Shift used with another key is not a toggle.
    _ = try f.s.processKey(Key.shift_l, 0);
    _ = try f.s.processKey('A', Mod.shift);
    _ = try f.s.processKey(Key.shift_l, Mod.release);
    try testing.expect(f.s.ascii_mode);
    _ = try f.s.processKey(Key.shift_l, 0);
    _ = try f.s.processKey(Key.shift_l, Mod.release);
    try testing.expect(!f.s.ascii_mode);

    // Toggling mid-composition commits the letters.
    try f.typeStr("zhong");
    _ = try f.s.processKey(Key.shift_r, 0);
    _ = try f.s.processKey(Key.shift_r, Mod.release);
    try testing.expectEqualStrings("zhong", try f.commit());
}

test "shortcuts pass through" {
    const f = try Fixture.init();
    defer f.deinit();
    try testing.expect(!try f.s.processKey('c', Mod.control));
    try testing.expect(!f.s.isComposing());
    // Shifted letters are left to the application when idle.
    try testing.expect(!try f.s.processKey('A', Mod.shift));
}

test "paging and highlight" {
    const f = try Fixture.init();
    defer f.deinit();
    f.s.setPageSize(2);
    try f.typeStr("zhong");
    try testing.expect(f.s.candidateCount() >= 3);
    try testing.expectEqual(@as(usize, 2), f.s.pageLen());
    try testing.expect(f.s.hasNextPage());
    _ = try f.key('=');
    try testing.expectEqual(@as(usize, 1), f.s.page);
    _ = try f.key('-');
    try testing.expectEqual(@as(usize, 0), f.s.page);
    _ = try f.key(Key.down);
    _ = try f.key(Key.down);
    try testing.expectEqual(@as(usize, 1), f.s.page);
    try testing.expectEqual(@as(usize, 0), f.s.highlight);
    const expect = f.cand(2);
    var buf: [16]u8 = undefined;
    @memcpy(buf[0..expect.len], expect);
    _ = try f.key(' ');
    try testing.expectEqualStrings(buf[0..expect.len], try f.commit());
}

test "user words" {
    const f = try Fixture.init();
    defer f.deinit();
    // Build 中人 out of two picks; it becomes a learned phrase.
    try f.typeStr("zhongren");
    var i: usize = 0;
    while (!std.mem.eql(u8, f.cand(i), "中")) i += 1;
    _ = try f.s.select(i);
    try testing.expectEqualStrings("人", f.cand(0));
    _ = try f.s.select(0);
    try testing.expectEqualStrings("中人", try f.commit());
    try testing.expect(f.engine.user.word_count >= 3);

    try f.typeStr("zhongren");
    try testing.expectEqualStrings("中人", f.cand(0));
    // Forget it again.
    try testing.expect(try f.s.forget(0));
    const pinyin = @import("pinyin.zig");
    const ids = [_]pinyin.SyllableId{ pinyin.lookup("zhong").?, pinyin.lookup("ren").? };
    try testing.expectEqual(@as(u32, 0), f.engine.user.countOf(&ids, "中人"));
}

test "long and odd input does not break" {
    const f = try Fixture.init();
    defer f.deinit();
    for (0..100) |_| _ = try f.key('a');
    try testing.expect(f.s.input_len <= 64);
    _ = try f.key(Key.escape);
    try f.typeStr("vvvv");
    try testing.expect(f.s.candidateCount() >= 1);
    try testing.expectEqualStrings("vvvv", f.cand(0));
    _ = try f.key(' ');
    try testing.expectEqualStrings("vvvv", try f.commit());
    try f.typeStr("''");
    try testing.expect(!f.s.isComposing());
}

fn fuzzKeys(f: *Fixture, smith: *std.testing.Smith) anyerror!void {
    const keys = [_]u32{
        'a',           'n',        'i',           'h',       'o',        'z',
        'g',           'u',        'x',           'e',       'm',        'v',
        '\'',          ' ',        '1',           '2',       '3',        '-',
        '=',           ',',        '.',           Key.backspace, Key.escape, Key.@"return",
        Key.up,        Key.down,   Key.page_down, Key.shift_l,
    };
    f.s.reset();
    var n: usize = 0;
    while (!smith.eosWeightedSimple(20, 1) and n < 400) : (n += 1) {
        const k = keys[smith.index(keys.len)];
        const release = k == Key.shift_l and smith.value(bool);
        _ = try f.s.processKey(k, if (release) Mod.release else 0);
        // Invariants.
        try testing.expect(f.s.input_len <= 64);
        try testing.expect(f.s.consumed <= f.s.input_len);
        try testing.expect(std.unicode.utf8ValidateSlice(f.s.preedit()));
        try testing.expect(std.unicode.utf8ValidateSlice(f.s.pendingCommit()));
        if (f.s.isComposing() and !f.s.ascii_mode) try testing.expect(f.s.candidateCount() > 0);
        try testing.expect(f.s.highlight < @max(1, f.s.pageLen()));
        _ = try f.s.takeCommit();
    }
}

test "fuzz key sequences" {
    const f = try Fixture.init();
    defer f.deinit();
    try std.testing.fuzz(f, fuzzKeys, .{});
}

test "random key sequences" {
    // Deterministic stand-in for the fuzzer, run with every `zig build test`.
    const f = try Fixture.init();
    defer f.deinit();
    var prng = std.Random.DefaultPrng.init(0x7a776f7264);
    var buf: [256]u8 = undefined;
    for (0..300) |_| {
        prng.random().bytes(&buf);
        var smith: std.testing.Smith = .{ .in = &buf };
        try fuzzKeys(f, &smith);
    }
}
