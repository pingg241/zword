//! zword core engine. The C interface (include/zword.h) is exported from
//! capi.zig; Zig users can import the modules directly.

const std = @import("std");

pub const pinyin = @import("pinyin.zig");
pub const dict = @import("dict.zig");
pub const userdb = @import("userdb.zig");
pub const rank = @import("rank.zig");
pub const engine = @import("engine.zig");
pub const session = @import("session.zig");
pub const capi = @import("capi.zig");

pub const Engine = engine.Engine;
pub const Session = session.Session;
pub const Key = session.Key;
pub const Mod = session.Mod;

comptime {
    _ = capi;
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
