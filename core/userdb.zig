//! What the user has typed: word counts keyed by syllables, and counts of
//! word pairs. Kept in memory as a small trie and saved as a text file.
//!
//! File format (UTF-8, one record per line, fields separated by TAB):
//!   W  count  tick  syllables  text     a word and how often it was chosen
//!   B  count  left  right               a pair of words typed in a row
//! `tick` is a commit counter, for ageing entries later.

const std = @import("std");
const pinyin = @import("pinyin.zig");
const SyllableId = pinyin.SyllableId;

pub const max_entries = 200_000;

pub const Word = struct {
    text: []const u8,
    count: u32,
    tick: u64,
};

pub const Node = struct {
    syllable: SyllableId,
    children: std.ArrayList(u32) = .empty,
    words: std.ArrayList(Word) = .empty,
};

pub const UserDb = struct {
    gpa: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,
    bigrams: std.StringHashMapUnmanaged(u32) = .empty,
    word_count: usize = 0,
    tick: u64 = 0,
    dirty: bool = false,

    pub fn init(gpa: std.mem.Allocator) !UserDb {
        var db: UserDb = .{ .gpa = gpa };
        try db.nodes.append(gpa, .{ .syllable = std.math.maxInt(SyllableId) });
        return db;
    }

    pub fn deinit(db: *UserDb) void {
        for (db.nodes.items) |*n| {
            for (n.words.items) |w| db.gpa.free(w.text);
            n.words.deinit(db.gpa);
            n.children.deinit(db.gpa);
        }
        db.nodes.deinit(db.gpa);
        var it = db.bigrams.keyIterator();
        while (it.next()) |k| db.gpa.free(k.*);
        db.bigrams.deinit(db.gpa);
        db.* = undefined;
    }

    pub fn root(db: *const UserDb) u32 {
        _ = db;
        return 0;
    }

    pub fn node(db: *const UserDb, i: u32) *const Node {
        return &db.nodes.items[i];
    }

    pub fn findChild(db: *const UserDb, n: u32, id: SyllableId) ?u32 {
        for (db.nodes.items[n].children.items) |c| {
            if (db.nodes.items[c].syllable == id) return c;
        }
        return null;
    }

    pub fn find(db: *const UserDb, ids: []const SyllableId) ?u32 {
        var n = db.root();
        for (ids) |id| n = db.findChild(n, id) orelse return null;
        return n;
    }

    fn findOrAdd(db: *UserDb, ids: []const SyllableId) !u32 {
        var n = db.root();
        for (ids) |id| {
            n = db.findChild(n, id) orelse blk: {
                const idx: u32 = @intCast(db.nodes.items.len);
                try db.nodes.append(db.gpa, .{ .syllable = id });
                try db.nodes.items[n].children.append(db.gpa, idx);
                break :blk idx;
            };
        }
        return n;
    }

    /// Count of `text` under exactly these syllables, 0 if never chosen.
    pub fn countOf(db: *const UserDb, ids: []const SyllableId, text: []const u8) u32 {
        const n = db.find(ids) orelse return 0;
        for (db.nodes.items[n].words.items) |w| {
            if (std.mem.eql(u8, w.text, text)) return w.count;
        }
        return 0;
    }

    /// Records that the user chose `text` for `ids`.
    pub fn learn(db: *UserDb, ids: []const SyllableId, text: []const u8) !void {
        try db.add(ids, text, 1, null);
    }

    fn add(db: *UserDb, ids: []const SyllableId, text: []const u8, count: u32, tick: ?u64) !void {
        if (ids.len == 0 or text.len == 0 or text.len > 255) return;
        if (tick == null) db.tick += 1;
        const t = tick orelse db.tick;
        const n = try db.findOrAdd(ids);
        const list = &db.nodes.items[n].words;
        for (list.items) |*w| {
            if (std.mem.eql(u8, w.text, text)) {
                w.count +|= count;
                w.tick = @max(w.tick, t);
                db.dirty = true;
                return;
            }
        }
        if (db.word_count >= max_entries) return;
        const owned = try db.gpa.dupe(u8, text);
        errdefer db.gpa.free(owned);
        try list.append(db.gpa, .{ .text = owned, .count = count, .tick = t });
        db.word_count += 1;
        db.dirty = true;
    }

    /// Removes a learned word. Returns true if it existed.
    pub fn forget(db: *UserDb, ids: []const SyllableId, text: []const u8) bool {
        const n = db.find(ids) orelse return false;
        const list = &db.nodes.items[n].words;
        for (list.items, 0..) |w, i| {
            if (std.mem.eql(u8, w.text, text)) {
                db.gpa.free(w.text);
                _ = list.orderedRemove(i);
                db.word_count -= 1;
                db.dirty = true;
                return true;
            }
        }
        return false;
    }

    fn bigramKey(buf: []u8, left: []const u8, right: []const u8) ?[]const u8 {
        if (left.len + right.len + 1 > buf.len) return null;
        @memcpy(buf[0..left.len], left);
        buf[left.len] = 0;
        @memcpy(buf[left.len + 1 ..][0..right.len], right);
        return buf[0 .. left.len + 1 + right.len];
    }

    pub fn learnBigram(db: *UserDb, left: []const u8, right: []const u8) !void {
        try db.addBigram(left, right, 1);
    }

    fn addBigram(db: *UserDb, left: []const u8, right: []const u8, count: u32) !void {
        var buf: [512]u8 = undefined;
        const key = bigramKey(&buf, left, right) orelse return;
        if (db.bigrams.getPtr(key)) |c| {
            c.* +|= count;
        } else {
            if (db.bigrams.count() >= max_entries) return;
            const owned = try db.gpa.dupe(u8, key);
            errdefer db.gpa.free(owned);
            try db.bigrams.put(db.gpa, owned, count);
        }
        db.dirty = true;
    }

    pub fn bigramCount(db: *const UserDb, left: []const u8, right: []const u8) u32 {
        if (db.bigrams.count() == 0) return 0;
        var buf: [512]u8 = undefined;
        const key = bigramKey(&buf, left, right) orelse return 0;
        return db.bigrams.get(key) orelse 0;
    }

    /// Reads records written by `save`. Malformed lines are skipped.
    pub fn load(db: *UserDb, src: []const u8) !void {
        var lines = std.mem.splitScalar(u8, src, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0 or line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, '\t');
            const kind = f.next() orelse continue;
            const count = std.fmt.parseInt(u32, f.next() orelse continue, 10) catch continue;
            if (std.mem.eql(u8, kind, "W")) {
                const tick = std.fmt.parseInt(u64, f.next() orelse continue, 10) catch continue;
                const py = f.next() orelse continue;
                const text = f.next() orelse continue;
                var ids: [16]SyllableId = undefined;
                var n: usize = 0;
                var ok = true;
                var it = std.mem.tokenizeScalar(u8, py, ' ');
                while (it.next()) |s| {
                    if (n == ids.len) {
                        ok = false;
                        break;
                    }
                    ids[n] = pinyin.lookup(s) orelse {
                        ok = false;
                        break;
                    };
                    n += 1;
                }
                if (!ok or n == 0 or !std.unicode.utf8ValidateSlice(text)) continue;
                try db.add(ids[0..n], text, count, tick);
                db.tick = @max(db.tick, tick);
            } else if (std.mem.eql(u8, kind, "B")) {
                const left = f.next() orelse continue;
                const right = f.next() orelse continue;
                if (!std.unicode.utf8ValidateSlice(left) or !std.unicode.utf8ValidateSlice(right)) continue;
                try db.addBigram(left, right, count);
            }
        }
        db.dirty = false;
    }

    pub fn save(db: *const UserDb, w: *std.Io.Writer) !void {
        try w.writeAll("# zword user dictionary v1\n");
        var path: [16]SyllableId = undefined;
        try db.saveNode(w, 0, &path, 0);
        var it = db.bigrams.iterator();
        while (it.next()) |e| {
            const k = e.key_ptr.*;
            const sep = std.mem.indexOfScalar(u8, k, 0).?;
            try w.print("B\t{d}\t{s}\t{s}\n", .{ e.value_ptr.*, k[0..sep], k[sep + 1 ..] });
        }
    }

    fn saveNode(db: *const UserDb, w: *std.Io.Writer, n: u32, path: []SyllableId, depth: usize) !void {
        const nd = &db.nodes.items[n];
        for (nd.words.items) |word| {
            try w.print("W\t{d}\t{d}\t", .{ word.count, word.tick });
            for (path[0..depth], 0..) |id, i| {
                if (i > 0) try w.writeByte(' ');
                try w.writeAll(pinyin.spelling(id));
            }
            try w.print("\t{s}\n", .{word.text});
        }
        if (depth == path.len) return;
        for (nd.children.items) |c| {
            path[depth] = db.nodes.items[c].syllable;
            try db.saveNode(w, c, path, depth + 1);
        }
    }
};

test "learn, save and load" {
    const gpa = std.testing.allocator;
    var db = try UserDb.init(gpa);
    defer db.deinit();
    const ids = [_]SyllableId{ pinyin.lookup("ni").?, pinyin.lookup("hao").? };
    try db.learn(&ids, "你好");
    try db.learn(&ids, "你好");
    try db.learn(ids[0..1], "你");
    try db.learnBigram("你", "好");
    try std.testing.expectEqual(@as(u32, 2), db.countOf(&ids, "你好"));
    try std.testing.expectEqual(@as(u32, 1), db.bigramCount("你", "好"));

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try db.save(&out.writer);

    var db2 = try UserDb.init(gpa);
    defer db2.deinit();
    try db2.load(out.written());
    try std.testing.expectEqual(@as(u32, 2), db2.countOf(&ids, "你好"));
    try std.testing.expectEqual(@as(u32, 1), db2.countOf(ids[0..1], "你"));
    try std.testing.expectEqual(@as(u32, 1), db2.bigramCount("你", "好"));
    try std.testing.expect(!db2.dirty);

    try std.testing.expect(db2.forget(&ids, "你好"));
    try std.testing.expectEqual(@as(u32, 0), db2.countOf(&ids, "你好"));

    // Garbage is ignored.
    try db2.load("W\tx\nW\t1\t2\tnotpinyin\t字\nB\t3\n\xff\xfe");
}
