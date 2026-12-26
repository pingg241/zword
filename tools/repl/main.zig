//! repl: try the engine from a terminal.
//!
//!   repl --dict FILE [--user FILE] [--page N]       interactive
//!   repl --dict FILE --query PINYIN [-n N]          print candidates
//!   repl --dict FILE --check                        run the built-in checks
//!   repl --dict FILE --bench                        time candidate lookup
//!
//! Interactive input is a line of keys. Letters, digits and punctuation are
//! sent as typed; spaces between words are ignored, so use {space}. Named
//! keys: {space} {bs} {esc} {enter} {up} {down} {left} {right} {pgup} {pgdn}
//! {shift} (a Shift tap). Example: `nihao{space}`, `zhongguoren2`.

const std = @import("std");
const Io = std.Io;
const zword = @import("zword");
const Engine = zword.Engine;
const Session = zword.Session;
const Key = zword.Key;
const Mod = zword.Mod;

const named = [_]struct { []const u8, u32 }{
    .{ "space", ' ' },
    .{ "bs", Key.backspace },
    .{ "esc", Key.escape },
    .{ "enter", Key.@"return" },
    .{ "up", Key.up },
    .{ "down", Key.down },
    .{ "left", Key.left },
    .{ "right", Key.right },
    .{ "pgup", Key.page_up },
    .{ "pgdn", Key.page_down },
    .{ "tab", Key.tab },
};

/// Inputs and the first candidate they must produce with the shipped
/// dictionary. Kept to unambiguous, common cases.
const checks = [_]struct { []const u8, []const u8 }{
    .{ "zhongguo", "中国" },
    .{ "nihao", "你好" },
    .{ "women", "我们" },
    .{ "zhongguoren", "中国人" },
    .{ "xi'an", "西安" },
    .{ "beijing", "北京" },
    .{ "shanghai", "上海" },
    .{ "diannao", "电脑" },
    .{ "shurufa", "输入法" },
    .{ "zg", "中国" },
    .{ "bj", "北京" },
    .{ "zhongg", "中国" },
    .{ "jintiantianqihenhao", "今天天气很好" },
    .{ "womenyiqiqu", "我们一起去" },
    .{ "zhonghuarenmingongheguo", "中华人民共和国" },
    .{ "lvse", "绿色" },
    .{ "nvren", "女人" },
};

fn printState(w: *Io.Writer, s: *Session) !void {
    const commit = try s.takeCommit();
    if (commit.len > 0) try w.print("commit: {s}\n", .{commit});
    if (s.isComposing()) {
        try w.print("preedit: {s}\n ", .{s.preedit()});
        const start = s.pageStart();
        for (0..s.pageLen()) |i| {
            const mark: []const u8 = if (i == s.highlight) "*" else "";
            try w.print(" {d}.{s}{s}", .{ i + 1, mark, s.candidateText(start + i) });
        }
        try w.print("   [{d}/{d}]\n", .{ s.page + 1, (s.candidateCount() + s.page_size - 1) / s.page_size });
    } else if (s.ascii_mode) {
        try w.writeAll("(English mode)\n");
    }
}

fn feedLine(s: *Session, line: []const u8) !void {
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];
        if (c == '{') {
            const close = std.mem.indexOfScalarPos(u8, line, i, '}') orelse line.len;
            const name = line[i + 1 .. @min(close, line.len)];
            i = close + 1;
            if (std.mem.eql(u8, name, "shift")) {
                _ = try s.processKey(Key.shift_l, 0);
                _ = try s.processKey(Key.shift_l, Mod.release);
                continue;
            }
            for (named) |n| {
                if (std.mem.eql(u8, n[0], name)) _ = try s.processKey(n[1], 0);
            }
            continue;
        }
        i += 1;
        if (c == ' ' or c == '\r') continue;
        const mods: u32 = if (c >= 'A' and c <= 'Z') Mod.shift else 0;
        _ = try s.processKey(c, mods);
    }
}

fn typeQuery(s: *Session, q: []const u8) !void {
    s.reset();
    for (q) |c| _ = try s.processKey(c, 0);
}

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var dict_path: ?[]const u8 = null;
    var user_path: ?[]const u8 = null;
    var query: ?[]const u8 = null;
    var n: usize = 10;
    var page: usize = 6;
    var check = false;
    var bench = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const has_val = i + 1 < args.len;
        if (std.mem.eql(u8, a, "--dict") and has_val) {
            i += 1;
            dict_path = args[i];
        } else if (std.mem.eql(u8, a, "--user") and has_val) {
            i += 1;
            user_path = args[i];
        } else if (std.mem.eql(u8, a, "--query") and has_val) {
            i += 1;
            query = args[i];
        } else if (std.mem.eql(u8, a, "-n") and has_val) {
            i += 1;
            n = std.fmt.parseInt(usize, args[i], 10) catch 10;
        } else if (std.mem.eql(u8, a, "--page") and has_val) {
            i += 1;
            page = std.fmt.parseInt(usize, args[i], 10) catch 6;
        } else if (std.mem.eql(u8, a, "--check")) {
            check = true;
        } else if (std.mem.eql(u8, a, "--bench")) {
            bench = true;
        } else {
            std.process.fatal("unknown argument: {s}", .{a});
        }
    }

    var out_buf: [4096]u8 = undefined;
    var fw = Io.File.stdout().writer(io, &out_buf);
    const w = &fw.interface;
    defer w.flush() catch {};

    const engine = Engine.open(gpa, dict_path orelse "zword.dict", user_path) catch |err|
        std.process.fatal("cannot open dictionary: {t}", .{err});
    defer engine.close();
    var s = Session.init(gpa, engine);
    defer s.deinit();
    s.setPageSize(page);
    s.learning = !check and !bench and query == null;

    if (query) |q| {
        try typeQuery(&s, q);
        for (0..@min(n, s.candidateCount())) |k| try w.print("{s}\n", .{s.candidateText(k)});
        return 0;
    }

    if (check) {
        var failed: usize = 0;
        for (checks) |c| {
            try typeQuery(&s, c[0]);
            const got = if (s.candidateCount() > 0) s.candidateText(0) else "";
            const ok = std.mem.eql(u8, got, c[1]);
            if (!ok) failed += 1;
            try w.print("{s} {s:<28} {s} (want {s})\n", .{ if (ok) "ok  " else "FAIL", c[0], got, c[1] });
        }
        try w.print("{d}/{d} passed\n", .{ checks.len - failed, checks.len });
        return if (failed == 0) 0 else 1;
    }

    if (bench) {
        const inputs = [_][]const u8{ "zhongguo", "nihao", "jintiantianqihenhao", "zhonghuarenmingongheguo", "shi", "yi", "zg", "xian", "woaibeijingtiananmen", "wo" };
        const rounds = 50;
        const t0 = Io.Clock.awake.now(io);
        for (0..rounds) |_| {
            for (inputs) |q| try typeQuery(&s, q);
        }
        const t1 = Io.Clock.awake.now(io);
        const ns: u64 = @intCast(t0.durationTo(t1).nanoseconds);
        var keys: usize = 0;
        for (inputs) |q| keys += q.len;
        try w.print("{d} key presses in {d} ms: {d} us per key\n", .{ keys * rounds, ns / 1_000_000, ns / 1000 / (keys * rounds) });
        return 0;
    }

    try w.writeAll("zword repl. Type pinyin, {space} to pick, digits to choose, {esc} to clear, Ctrl-D to quit.\n> ");
    try w.flush();
    var in_buf: [4096]u8 = undefined;
    var fr = Io.File.stdin().reader(io, &in_buf);
    while (try fr.interface.takeDelimiter('\n')) |line| {
        try feedLine(&s, line);
        try printState(w, &s);
        try w.writeAll("> ");
        try w.flush();
    }
    try w.writeAll("\n");
    return 0;
}
