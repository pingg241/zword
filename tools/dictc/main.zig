//! dictc: compiles a zword source dictionary into the binary trie format.
//!
//!   dictc [--bigrams FILE] -o OUT INPUT
//!
//! INPUT is the text format written by tools/dictgen (`text<TAB>syllables
//! <TAB>freq` per line), optionally xz-compressed. The optional bigram file
//! has lines `left<TAB>right<TAB>count`, e.g. counted from a segmented corpus.

const std = @import("std");
const Io = std.Io;
const zword = @import("zword");
const dict = zword.dict;
const pinyin = zword.pinyin;

const usage = "usage: dictc [--bigrams FILE] -o OUT INPUT\n";

fn readMaybeXz(io: Io, gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    const raw = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 30));
    if (raw.len < 6 or !std.mem.eql(u8, raw[0..6], &.{ 0xFD, '7', 'z', 'X', 'Z', 0x00 })) return raw;
    defer gpa.free(raw);
    var in: Io.Reader = .fixed(raw);
    var xz = try std.compress.xz.Decompress.init(&in, gpa, try gpa.alloc(u8, 1 << 16));
    defer xz.deinit();
    return xz.reader.allocRemaining(gpa, .limited(1 << 30));
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var out_path: ?[]const u8 = null;
    var in_path: ?[]const u8 = null;
    var bigram_path: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "-o") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if (std.mem.eql(u8, a, "--bigrams") and i + 1 < args.len) {
            i += 1;
            bigram_path = args[i];
        } else if (a.len > 0 and a[0] != '-' and in_path == null) {
            in_path = a;
        } else {
            std.process.fatal("{s}", .{usage});
        }
    }
    const out = out_path orelse std.process.fatal("{s}", .{usage});
    const input = in_path orelse std.process.fatal("{s}", .{usage});

    const src = readMaybeXz(io, gpa, input) catch |err|
        std.process.fatal("cannot read {s}: {t}", .{ input, err });
    defer gpa.free(src);

    var entries: std.ArrayList(dict.Entry) = .empty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    var skipped: usize = 0;
    var line_no: usize = 0;
    while (lines.next()) |line| {
        line_no += 1;
        var ids: [dict.max_word_syllables]pinyin.SyllableId = undefined;
        const e = dict.parseSourceLine(line, &ids) orelse {
            const t = std.mem.trim(u8, line, " \r");
            if (t.len > 0 and t[0] != '#') skipped += 1;
            continue;
        };
        try entries.append(arena, .{
            .syllables = try arena.dupe(pinyin.SyllableId, e.syllables),
            .text = e.text,
            .freq = e.freq,
        });
    }

    var bigrams: std.ArrayList(dict.BigramEntry) = .empty;
    if (bigram_path) |bp| {
        const bsrc = readMaybeXz(io, arena, bp) catch |err|
            std.process.fatal("cannot read {s}: {t}", .{ bp, err });
        var bl = std.mem.splitScalar(u8, bsrc, '\n');
        while (bl.next()) |line| {
            var f = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\r"), '\t');
            const l = f.next() orelse continue;
            const r = f.next() orelse continue;
            const c = std.fmt.parseFloat(f64, f.next() orelse continue) catch continue;
            if (l.len == 0 or r.len == 0 or l[0] == '#' or c <= 0) continue;
            try bigrams.append(arena, .{ .left = l, .right = r, .count = c });
        }
    }

    const bytes = try dict.build(gpa, entries.items, bigrams.items, .{});
    defer gpa.free(bytes);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = out, .data = bytes });

    const d = try dict.Dict.fromBytes(bytes);
    var buf: [256]u8 = undefined;
    var w = Io.File.stdout().writer(io, &buf);
    try w.interface.print("dictc: {d} entries ({d} skipped), {d} nodes, {d} bigrams, {d} bytes -> {s}\n", .{
        entries.items.len, skipped, d.nodes.len, d.bigrams.len, bytes.len, out,
    });
    try w.interface.flush();
}
