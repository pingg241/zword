//! C ABI for include/zword.h.

const std = @import("std");
const builtin = @import("builtin");
const Engine = @import("engine.zig").Engine;
const Session = @import("session.zig").Session;

const gpa: std.mem.Allocator = if (builtin.link_libc) std.heap.c_allocator else std.heap.smp_allocator;

pub const version = "0.1.0";

const ZWORD_OK = 0;
const ZWORD_ERR_NOT_FOUND = 1;
const ZWORD_ERR_BAD_DICT = 2;
const ZWORD_ERR_VERSION = 3;
const ZWORD_ERR_NO_MEMORY = 4;
const ZWORD_ERR_IO = 5;
const ZWORD_ERR_INVALID = 6;

/// Strings returned by preedit/candidate live in their own buffers so a
/// caller may hold the preedit while reading candidates.
const Strings = struct {
    preedit: std.ArrayList(u8) = .empty,
    commit: std.ArrayList(u8) = .empty,
    cands: std.ArrayList(u8) = .empty,
    cand_offs: [16]usize = undefined,
};

const Handle = struct {
    s: Session,
    strings: Strings = .{},
};

fn handle(p: *anyopaque) *Handle {
    return @ptrCast(@alignCast(p));
}

fn chandle(p: *const anyopaque) *const Handle {
    return @ptrCast(@alignCast(p));
}

export fn zword_version() [*:0]const u8 {
    return version;
}

export fn zword_engine_open(dict_path: ?[*:0]const u8, user_path: ?[*:0]const u8, err_out: ?*c_int) ?*anyopaque {
    const set = struct {
        fn f(e: ?*c_int, v: c_int) void {
            if (e) |p| p.* = v;
        }
    }.f;
    const dp = dict_path orelse {
        set(err_out, ZWORD_ERR_INVALID);
        return null;
    };
    const up: ?[]const u8 = if (user_path) |u| std.mem.span(u) else null;
    const e = Engine.open(gpa, std.mem.span(dp), up) catch |err| {
        set(err_out, switch (err) {
            error.DictionaryNotFound => ZWORD_ERR_NOT_FOUND,
            error.BadDictionary => ZWORD_ERR_BAD_DICT,
            error.UnsupportedVersion => ZWORD_ERR_VERSION,
            error.OutOfMemory => ZWORD_ERR_NO_MEMORY,
            error.ReadFailed => ZWORD_ERR_IO,
        });
        return null;
    };
    set(err_out, ZWORD_OK);
    return e;
}

export fn zword_engine_close(e: ?*anyopaque) void {
    const p = e orelse return;
    const engine: *Engine = @ptrCast(@alignCast(p));
    engine.close();
}

export fn zword_engine_save(e: ?*anyopaque) c_int {
    const p = e orelse return ZWORD_ERR_INVALID;
    const engine: *Engine = @ptrCast(@alignCast(p));
    engine.save() catch return ZWORD_ERR_IO;
    return ZWORD_OK;
}

export fn zword_session_new(e: ?*anyopaque) ?*anyopaque {
    const p = e orelse return null;
    const engine: *Engine = @ptrCast(@alignCast(p));
    const h = gpa.create(Handle) catch return null;
    h.* = .{ .s = Session.init(gpa, engine) };
    return h;
}

export fn zword_session_free(p: ?*anyopaque) void {
    const h = handle(p orelse return);
    h.s.deinit();
    h.strings.preedit.deinit(gpa);
    h.strings.commit.deinit(gpa);
    h.strings.cands.deinit(gpa);
    gpa.destroy(h);
}

export fn zword_session_process_key(p: ?*anyopaque, key: u32, mods: u32) c_int {
    const h = handle(p orelse return 0);
    const handled = h.s.processKey(key, mods) catch {
        h.s.reset();
        return 1;
    };
    return @intFromBool(handled);
}

export fn zword_session_reset(p: ?*anyopaque) void {
    handle(p orelse return).s.reset();
}

export fn zword_session_is_composing(p: ?*const anyopaque) c_int {
    return @intFromBool(chandle(p orelse return 0).s.isComposing());
}

fn zstr(list: *std.ArrayList(u8), bytes: []const u8) [*:0]const u8 {
    list.clearRetainingCapacity();
    list.ensureTotalCapacity(gpa, bytes.len + 1) catch return "";
    list.appendSliceAssumeCapacity(bytes);
    list.appendAssumeCapacity(0);
    return @ptrCast(list.items.ptr);
}

export fn zword_session_take_commit(p: ?*anyopaque) ?[*:0]const u8 {
    const h = handle(p orelse return null);
    if (h.s.pendingCommit().len == 0) return null;
    const t = h.s.takeCommit() catch return null;
    return zstr(&h.strings.commit, t);
}

export fn zword_session_preedit(p: ?*anyopaque) [*:0]const u8 {
    const h = handle(p orelse return "");
    return zstr(&h.strings.preedit, h.s.preedit());
}

export fn zword_session_preedit_cursor(p: ?*const anyopaque) usize {
    return chandle(p orelse return 0).s.preedit_cursor;
}

export fn zword_session_candidate_count(p: ?*const anyopaque) usize {
    return chandle(p orelse return 0).s.pageLen();
}

export fn zword_session_candidate(p: ?*anyopaque, i: usize) [*:0]const u8 {
    const h = handle(p orelse return "");
    const s = &h.s;
    if (i >= s.pageLen()) return "";
    // Keep every candidate of the page alive at once.
    const st = &h.strings;
    st.cands.clearRetainingCapacity();
    const n = s.pageLen();
    for (0..n) |k| {
        st.cand_offs[k] = st.cands.items.len;
        st.cands.appendSlice(gpa, s.candidateText(s.pageStart() + k)) catch return "";
        st.cands.append(gpa, 0) catch return "";
    }
    return @ptrCast(st.cands.items.ptr + st.cand_offs[i]);
}

export fn zword_session_highlight(p: ?*const anyopaque) usize {
    return chandle(p orelse return 0).s.highlight;
}

export fn zword_session_total_candidates(p: ?*const anyopaque) usize {
    return chandle(p orelse return 0).s.candidateCount();
}

export fn zword_session_page(p: ?*const anyopaque) usize {
    return chandle(p orelse return 0).s.page;
}

export fn zword_session_has_prev_page(p: ?*const anyopaque) c_int {
    return @intFromBool(chandle(p orelse return 0).s.hasPrevPage());
}

export fn zword_session_has_next_page(p: ?*const anyopaque) c_int {
    return @intFromBool(chandle(p orelse return 0).s.hasNextPage());
}

export fn zword_session_prev_page(p: ?*anyopaque) c_int {
    return @intFromBool(handle(p orelse return 0).s.prevPage());
}

export fn zword_session_next_page(p: ?*anyopaque) c_int {
    return @intFromBool(handle(p orelse return 0).s.nextPage());
}

export fn zword_session_select(p: ?*anyopaque, i: usize) c_int {
    const h = handle(p orelse return 0);
    const done = h.s.selectOnPage(i) catch {
        h.s.reset();
        return 0;
    };
    return @intFromBool(done);
}

export fn zword_session_forget(p: ?*anyopaque, i: usize) c_int {
    const h = handle(p orelse return 0);
    const s = &h.s;
    if (i >= s.pageLen()) return 0;
    const ok = s.forget(s.pageStart() + i) catch return 0;
    return @intFromBool(ok);
}

export fn zword_session_set_page_size(p: ?*anyopaque, n: usize) void {
    handle(p orelse return).s.setPageSize(n);
}

export fn zword_session_ascii_mode(p: ?*const anyopaque) c_int {
    return @intFromBool(chandle(p orelse return 0).s.ascii_mode);
}

export fn zword_session_set_ascii_mode(p: ?*anyopaque, on: c_int) void {
    const s = &handle(p orelse return).s;
    if (s.isComposing()) s.reset();
    s.ascii_mode = on != 0;
}

export fn zword_session_set_learning(p: ?*anyopaque, on: c_int) void {
    handle(p orelse return).s.learning = on != 0;
}
