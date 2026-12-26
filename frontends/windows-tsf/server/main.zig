//! zword-server: the per-user process that runs the pinyin engine for the
//! TSF text service (and, on Linux, for protocol tests).
//!
//!   zword-server [--dict FILE] [--user FILE] [--pipe NAME]      Windows
//!   zword-server --socket PATH [--dict FILE] [--user FILE]      Linux/test
//!
//! Defaults on Windows: dictionary next to the executable, user dictionary in
//! %APPDATA%\zword\user.txt, pipe \\.\pipe\zword-<user name>.

const std = @import("std");
const builtin = @import("builtin");
const zword = @import("zword");
const protocol = @import("protocol.zig");

const is_windows = builtin.os.tag == .windows;

const Options = struct {
    dict: []const u8,
    user: ?[]const u8,
    endpoint: ?[]const u8,
};

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var dict: ?[]const u8 = null;
    var user: ?[]const u8 = null;
    var endpoint: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const val = if (i + 1 < args.len) args[i + 1] else null;
        if (std.mem.eql(u8, a, "--dict") and val != null) {
            dict = val;
            i += 1;
        } else if (std.mem.eql(u8, a, "--user") and val != null) {
            user = val;
            i += 1;
        } else if ((std.mem.eql(u8, a, "--pipe") or std.mem.eql(u8, a, "--socket")) and val != null) {
            endpoint = val;
            i += 1;
        } else {
            std.process.fatal("unknown argument: {s}", .{a});
        }
    }

    const exe_dir = std.process.executableDirPathAlloc(init.io, arena) catch ".";
    const dict_path = dict orelse try std.fs.path.join(arena, &.{ exe_dir, "zword.dict" });
    const user_path = user orelse blk: {
        const base = init.environ_map.get(if (is_windows) "APPDATA" else "XDG_DATA_HOME") orelse break :blk null;
        break :blk try std.fs.path.join(arena, &.{ base, "zword", "user.txt" });
    };

    const engine = zword.Engine.open(gpa, dict_path, user_path) catch |err|
        std.process.fatal("cannot open dictionary {s}: {t}", .{ dict_path, err });
    defer engine.close();

    if (is_windows) {
        const name = endpoint orelse blk: {
            const u = init.environ_map.get("USERNAME") orelse "default";
            break :blk try std.fmt.allocPrint(arena, "\\\\.\\pipe\\zword-{s}", .{u});
        };
        try windows.run(gpa, engine, name);
    } else {
        const path = endpoint orelse std.process.fatal("--socket PATH is required on this platform", .{});
        try posix.run(gpa, engine, path);
    }
    return 0;
}

const Client = struct {
    gpa: std.mem.Allocator,
    engine: *zword.Engine,
};

// ---------------------------------------------------------------------------
// Windows: named pipe, one thread per client.

const windows = if (is_windows) struct {
    const w = std.os.windows;
    const HANDLE = w.HANDLE;
    const DWORD = w.DWORD;
    const BOOL = w.BOOL;

    const PIPE_ACCESS_DUPLEX: DWORD = 0x00000003;
    const FILE_FLAG_FIRST_PIPE_INSTANCE: DWORD = 0x00080000;
    const PIPE_TYPE_BYTE: DWORD = 0;
    const PIPE_READMODE_BYTE: DWORD = 0;
    const PIPE_WAIT: DWORD = 0;
    const PIPE_REJECT_REMOTE_CLIENTS: DWORD = 0x00000008;
    const PIPE_UNLIMITED_INSTANCES: DWORD = 255;
    const ERROR_PIPE_CONNECTED: DWORD = 535;
    const ERROR_ACCESS_DENIED: DWORD = 5;
    const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));

    const SECURITY_ATTRIBUTES = extern struct {
        nLength: DWORD,
        lpSecurityDescriptor: ?*anyopaque,
        bInheritHandle: BOOL,
    };

    extern "kernel32" fn CreateNamedPipeW(
        name: [*:0]const u16,
        open_mode: DWORD,
        pipe_mode: DWORD,
        max_instances: DWORD,
        out_size: DWORD,
        in_size: DWORD,
        timeout: DWORD,
        sa: ?*SECURITY_ATTRIBUTES,
    ) callconv(.winapi) HANDLE;
    extern "kernel32" fn ConnectNamedPipe(pipe: HANDLE, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
    extern "kernel32" fn DisconnectNamedPipe(pipe: HANDLE) callconv(.winapi) BOOL;
    extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: DWORD, read: *DWORD, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
    extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: DWORD, written: *DWORD, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
    extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
    extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
    extern "kernel32" fn LocalFree(mem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "advapi32" fn ConvertStringSecurityDescriptorToSecurityDescriptorW(
        sddl: [*:0]const u16,
        revision: DWORD,
        sd: *?*anyopaque,
        size: ?*u32,
    ) callconv(.winapi) BOOL;

    /// System, administrators and the owner get full access; app containers
    /// (Store apps, Edge) may read and write, so the text service works in
    /// them too. Low-integrity processes may connect.
    const sddl = std.unicode.utf8ToUtf16LeStringLiteral("D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;OW)(A;;GRGW;;;AC)S:(ML;;NW;;;LW)");

    const Pipe = struct {
        h: HANDLE,

        pub fn readAll(p: Pipe, buf: []u8) !bool {
            var off: usize = 0;
            while (off < buf.len) {
                var n: DWORD = 0;
                if (ReadFile(p.h, buf.ptr + off, @intCast(buf.len - off), &n, null) == .FALSE or n == 0) {
                    return if (off == 0) false else error.Truncated;
                }
                off += n;
            }
            return true;
        }

        pub fn writeAll(p: Pipe, bytes: []const u8) !void {
            var off: usize = 0;
            while (off < bytes.len) {
                var n: DWORD = 0;
                if (WriteFile(p.h, bytes.ptr + off, @intCast(bytes.len - off), &n, null) == .FALSE) return error.WriteFailed;
                off += n;
            }
        }
    };

    fn clientThread(c: Client, h: HANDLE) void {
        protocol.serve(Pipe{ .h = h }, c.engine, c.gpa);
        _ = DisconnectNamedPipe(h);
        _ = CloseHandle(h);
        c.engine.save() catch {};
    }

    fn run(gpa: std.mem.Allocator, engine: *zword.Engine, name: []const u8) !void {
        const wname = try std.unicode.utf8ToUtf16LeAllocZ(gpa, name);
        defer gpa.free(wname);

        var sd: ?*anyopaque = null;
        if (ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, &sd, null) == .FALSE) sd = null;
        defer _ = LocalFree(sd);
        var sa: SECURITY_ATTRIBUTES = .{ .nLength = @sizeOf(SECURITY_ATTRIBUTES), .lpSecurityDescriptor = sd, .bInheritHandle = .FALSE };

        var first = true;
        while (true) {
            const flags = PIPE_ACCESS_DUPLEX | if (first) FILE_FLAG_FIRST_PIPE_INSTANCE else 0;
            const h = CreateNamedPipeW(wname, flags, PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, PIPE_UNLIMITED_INSTANCES, 64 * 1024, 64 * 1024, 0, if (sd != null) &sa else null);
            if (h == INVALID_HANDLE_VALUE) {
                // Another server already owns the name: nothing to do.
                if (first and GetLastError() == ERROR_ACCESS_DENIED) return;
                return error.CreatePipeFailed;
            }
            first = false;
            if (ConnectNamedPipe(h, null) == .FALSE and GetLastError() != ERROR_PIPE_CONNECTED) {
                _ = CloseHandle(h);
                continue;
            }
            const t = std.Thread.spawn(.{}, clientThread, .{ Client{ .gpa = gpa, .engine = engine }, h }) catch {
                _ = CloseHandle(h);
                continue;
            };
            t.detach();
        }
    }
} else struct {};

// ---------------------------------------------------------------------------
// POSIX: Unix domain socket, for tests on Linux.

const posix = if (!is_windows) struct {
    const c = std.c;

    const Sock = struct {
        fd: c_int,

        pub fn readAll(s: Sock, buf: []u8) !bool {
            var off: usize = 0;
            while (off < buf.len) {
                const n = c.read(s.fd, buf.ptr + off, buf.len - off);
                if (n <= 0) return if (off == 0) false else error.Truncated;
                off += @intCast(n);
            }
            return true;
        }

        pub fn writeAll(s: Sock, bytes: []const u8) !void {
            var off: usize = 0;
            while (off < bytes.len) {
                const n = c.write(s.fd, bytes.ptr + off, bytes.len - off);
                if (n <= 0) return error.WriteFailed;
                off += @intCast(n);
            }
        }
    };

    fn clientThread(cl: Client, fd: c_int) void {
        protocol.serve(Sock{ .fd = fd }, cl.engine, cl.gpa);
        _ = c.close(fd);
        cl.engine.save() catch {};
    }

    fn run(gpa: std.mem.Allocator, engine: *zword.Engine, path: []const u8) !void {
        const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
        if (fd < 0) return error.SocketFailed;
        var addr: c.sockaddr.un = .{ .family = c.AF.UNIX, .path = @splat(0) };
        if (path.len >= addr.path.len) return error.NameTooLong;
        @memcpy(addr.path[0..path.len], path);
        var zpath: [108]u8 = @splat(0);
        @memcpy(zpath[0..path.len], path);
        _ = c.unlink(@ptrCast(&zpath));
        if (c.bind(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.un)) != 0) return error.BindFailed;
        if (c.listen(fd, 16) != 0) return error.ListenFailed;
        while (true) {
            const cfd = c.accept(fd, null, null);
            if (cfd < 0) continue;
            const t = std.Thread.spawn(.{}, clientThread, .{ Client{ .gpa = gpa, .engine = engine }, cfd }) catch {
                _ = c.close(cfd);
                continue;
            };
            t.detach();
        }
    }
} else struct {};
