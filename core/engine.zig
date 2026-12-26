//! The shared, long-lived part of zword: the system dictionary (memory
//! mapped where possible) and the user dictionary. Sessions borrow it.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const dict_mod = @import("dict.zig");
const UserDb = @import("userdb.zig").UserDb;

pub const Dict = dict_mod.Dict;

/// Plain blocking I/O; the engine never needs concurrency from `Io`, and a
/// library must not install signal handlers as `Io.Threaded.init` does.
pub fn io() Io {
    return Io.Threaded.global_single_threaded.io();
}

/// A tiny lock: contention is rare (a commit while another session builds its
/// candidate list) and critical sections are short.
pub const Lock = struct {
    state: std.atomic.Value(u32) = .init(0),

    pub fn lock(l: *Lock) void {
        while (l.state.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    pub fn unlock(l: *Lock) void {
        l.state.store(0, .release);
    }
};

const Storage = union(enum) {
    mapped: struct { file: Io.File, map: Io.File.MemoryMap },
    owned: []align(4) u8,
    borrowed,
};

pub const Engine = struct {
    gpa: std.mem.Allocator,
    dict: Dict,
    storage: Storage,
    user: UserDb,
    user_path: ?[]u8 = null,
    lock: Lock = .{},

    pub const OpenError = error{ DictionaryNotFound, BadDictionary, UnsupportedVersion, OutOfMemory, ReadFailed };

    /// Opens the binary dictionary at `dict_path` and, if `user_path` is
    /// given, loads the user dictionary from it (a missing file is fine).
    pub fn open(gpa: std.mem.Allocator, dict_path: []const u8, user_path: ?[]const u8) OpenError!*Engine {
        const e = try gpa.create(Engine);
        errdefer gpa.destroy(e);
        e.* = .{ .gpa = gpa, .dict = undefined, .storage = .borrowed, .user = try UserDb.init(gpa) };
        errdefer e.user.deinit();

        const file = Io.Dir.cwd().openFile(io(), dict_path, .{}) catch return error.DictionaryNotFound;
        var keep_file = false;
        defer if (!keep_file) file.close(io());
        const len = file.length(io()) catch return error.ReadFailed;
        if (len < @sizeOf(dict_mod.Header) or len > std.math.maxInt(u32)) return error.BadDictionary;

        if (file.createMemoryMap(io(), .{
            .len = @intCast(len),
            .protection = .{ .read = true, .write = false },
            .populate = false,
        })) |map| {
            var m = map;
            e.dict = Dict.fromBytes(m.memory) catch |err| {
                m.destroy(io());
                return err;
            };
            e.storage = .{ .mapped = .{ .file = file, .map = m } };
            keep_file = true;
        } else |_| {
            // Fall back to reading the whole file.
            const buf = gpa.alignedAlloc(u8, .@"4", @intCast(len)) catch return error.OutOfMemory;
            errdefer gpa.free(buf);
            const n = file.readPositionalAll(io(), buf, 0) catch return error.ReadFailed;
            if (n != len) return error.ReadFailed;
            e.dict = try Dict.fromBytes(buf);
            e.storage = .{ .owned = buf };
        }
        errdefer e.releaseStorage();

        if (user_path) |p| {
            e.user_path = gpa.dupe(u8, p) catch return error.OutOfMemory;
            e.loadUser() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {},
            };
        }
        return e;
    }

    /// Uses dictionary bytes the caller keeps alive (tests, embedding).
    pub fn openBytes(gpa: std.mem.Allocator, bytes: []align(4) const u8) OpenError!*Engine {
        const e = try gpa.create(Engine);
        errdefer gpa.destroy(e);
        e.* = .{ .gpa = gpa, .dict = try Dict.fromBytes(bytes), .storage = .borrowed, .user = try UserDb.init(gpa) };
        return e;
    }

    fn releaseStorage(e: *Engine) void {
        switch (e.storage) {
            .mapped => |*m| {
                m.map.destroy(io());
                m.file.close(io());
            },
            .owned => |buf| e.gpa.free(buf),
            .borrowed => {},
        }
        e.storage = .borrowed;
    }

    pub fn close(e: *Engine) void {
        if (e.user.dirty) e.save() catch {};
        e.releaseStorage();
        e.user.deinit();
        if (e.user_path) |p| e.gpa.free(p);
        const gpa = e.gpa;
        gpa.destroy(e);
    }

    fn loadUser(e: *Engine) !void {
        const p = e.user_path orelse return;
        const src = Io.Dir.cwd().readFileAlloc(io(), p, e.gpa, .limited(64 << 20)) catch |err| switch (err) {
            error.FileNotFound => return,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.ReadFailed,
        };
        defer e.gpa.free(src);
        try e.user.load(src);
    }

    /// Writes the user dictionary to its file, atomically. No-op without a
    /// user path or when nothing changed.
    pub fn save(e: *Engine) !void {
        const p = e.user_path orelse return;
        e.lock.lock();
        defer e.lock.unlock();
        if (!e.user.dirty) return;

        var out: Io.Writer.Allocating = .init(e.gpa);
        defer out.deinit();
        try e.user.save(&out.writer);

        var af = try Io.Dir.cwd().createFileAtomic(io(), p, .{ .make_path = true, .replace = true });
        defer af.deinit(io());
        try af.file.writePositionalAll(io(), out.written(), 0);
        try af.replace(io());
        e.user.dirty = false;
    }
};
