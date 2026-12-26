//! Request handling for zword-server, independent of the transport.
//! See ../PROTOCOL.md.

const std = @import("std");
const zword = @import("zword");
const Session = zword.Session;

pub const version: u32 = 1;
pub const max_message = 64 * 1024;

pub const Op = enum(u8) {
    hello = 0,
    key = 1,
    select = 2,
    reset = 3,
    page = 4,
    set_ascii = 5,
    save = 6,
    _,
};

fn readInt(comptime T: type, p: []const u8, off: usize) ?T {
    if (off + @sizeOf(T) > p.len) return null;
    return std.mem.readInt(T, p[off..][0..@sizeOf(T)], .little);
}

/// Handles one request payload and writes the reply payload to `out`.
pub fn handle(s: *Session, payload: []const u8, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    var handled = false;
    if (payload.len > 0) switch (@as(Op, @fromBackingInt(@intCast(payload[0])))) {
        .hello => {},
        .key => {
            const key = readInt(u32, payload, 1) orelse 0;
            const mods = readInt(u32, payload, 5) orelse 0;
            handled = s.processKey(key, mods) catch blk: {
                s.reset();
                break :blk true;
            };
        },
        .select => {
            const i = readInt(u32, payload, 1) orelse 0;
            _ = s.selectOnPage(i) catch s.reset();
            handled = true;
        },
        .reset => s.reset(),
        .page => {
            const d = readInt(i32, payload, 1) orelse 0;
            _ = if (d < 0) s.prevPage() else s.nextPage();
            handled = true;
        },
        .set_ascii => {
            if (s.isComposing()) s.reset();
            s.ascii_mode = payload.len > 1 and payload[1] != 0;
        },
        .save => s.engine.save() catch {},
        _ => {},
    };
    try encodeState(s, handled, out, gpa);
}

fn putInt(out: *std.ArrayList(u8), gpa: std.mem.Allocator, comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try out.appendSlice(gpa, &b);
}

fn putStr(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    try putInt(out, gpa, u32, @intCast(s.len));
    try out.appendSlice(gpa, s);
}

pub fn encodeState(s: *Session, handled: bool, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    out.clearRetainingCapacity();
    const commit = try s.takeCommit();
    try out.appendSlice(gpa, &.{
        @intFromBool(handled),
        @intFromBool(s.isComposing()),
        @intFromBool(s.ascii_mode),
        @intCast(s.highlight),
        @intFromBool(s.hasPrevPage()),
        @intFromBool(s.hasNextPage()),
    });
    try putInt(out, gpa, u16, @intCast(@min(s.page, std.math.maxInt(u16))));
    try putInt(out, gpa, u32, @intCast(s.preedit_cursor));
    try putStr(out, gpa, commit);
    try putStr(out, gpa, s.preedit());
    const n = s.pageLen();
    try out.append(gpa, @intCast(n));
    for (0..n) |i| try putStr(out, gpa, s.candidateText(s.pageStart() + i));
}

/// Serves one connection: reads framed requests until the peer goes away.
/// `conn` needs `readAll(buf) !bool` (false at end of stream) and
/// `writeAll(bytes) !void`.
pub fn serve(conn: anytype, engine: *zword.Engine, gpa: std.mem.Allocator) void {
    var s = Session.init(gpa, engine);
    defer s.deinit();
    var req: std.ArrayList(u8) = .empty;
    defer req.deinit(gpa);
    var reply: std.ArrayList(u8) = .empty;
    defer reply.deinit(gpa);

    while (true) {
        var hdr: [4]u8 = undefined;
        const got = conn.readAll(&hdr) catch return;
        if (!got) return;
        const len = std.mem.readInt(u32, &hdr, .little);
        if (len > max_message) return;
        req.resize(gpa, len) catch return;
        if (!(conn.readAll(req.items) catch return)) return;
        handle(&s, req.items, &reply, gpa) catch return;
        var out_hdr: [4]u8 = undefined;
        std.mem.writeInt(u32, &out_hdr, @intCast(reply.items.len), .little);
        conn.writeAll(&out_hdr) catch return;
        conn.writeAll(reply.items) catch return;
    }
}
