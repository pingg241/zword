//! zword build.
//!
//!   zig build                      libzword (static + shared), dictc, repl,
//!                                  zword.dict, include/zword.h
//!   zig build test                 unit and C API tests
//!   zig build check                first-candidate checks on the real dictionary
//!   zig build repl                 interactive engine shell
//!   zig build -Dibus               also the IBus engine (Linux); see -Dsysprefix
//!   zig build -Dtarget=x86_64-windows-gnu
//!                                  zword-server.exe and zword_tsf.dll (Windows)
//!
//! The Fcitx5 addon is built with CMake against the installed libzword, see
//! frontends/fcitx5/README.md.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os = target.result.os.tag;
    const build_ibus = b.option(bool, "ibus", "Build the IBus engine (needs ibus-1.0 development files)") orelse false;
    // Paths baked into the frontends. Install with a matching `-p`, e.g.
    // `zig build -Dibus -Dsysprefix=/usr -p /usr` (or a DESTDIR staging dir).
    const sysprefix = b.option([]const u8, "sysprefix", "Prefix the files will finally live under (default /usr)") orelse "/usr";

    // -- Core ------------------------------------------------------------------
    const core = b.addModule("zword", .{
        .root_source_file = b.path("core/zword.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lib_static = b.addLibrary(.{
        .name = "zword",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("core/zword.zig"),
            .target = target,
            .optimize = optimize,
            // Linkable into shared objects such as the Fcitx5 addon.
            .pic = true,
        }),
    });
    lib_static.bundle_compiler_rt = true;
    lib_static.installHeader(b.path("include/zword.h"), "zword.h");
    b.installArtifact(lib_static);

    const lib_shared = b.addLibrary(.{
        .name = "zword",
        .linkage = .dynamic,
        .version = .{ .major = 0, .minor = 1, .patch = 0 },
        .root_module = b.createModule(.{
            .root_source_file = b.path("core/zword.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(lib_shared);

    // -- Tools -----------------------------------------------------------------
    // Tools that run during the build use the host target.
    const host = b.graph.host;
    const host_core = b.createModule(.{
        .root_source_file = b.path("core/zword.zig"),
        .target = host,
        .optimize = .ReleaseFast,
    });
    const dictc_host = b.addExecutable(.{
        .name = "dictc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/dictc/main.zig"),
            .target = host,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "zword", .module = host_core }},
        }),
    });

    const dictc = b.addExecutable(.{
        .name = "dictc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/dictc/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zword", .module = core }},
        }),
    });
    b.installArtifact(dictc);

    const repl = b.addExecutable(.{
        .name = "zword-repl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/repl/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zword", .module = core }},
        }),
    });
    b.installArtifact(repl);

    // -- Dictionary --------------------------------------------------------------
    const gen_dict = b.addRunArtifact(dictc_host);
    gen_dict.addArg("-o");
    const dict_file = gen_dict.addOutputFileArg("zword.dict");
    gen_dict.addFileArg(b.path("data/zword.dict.txt.xz"));
    const install_dict = b.addInstallFileWithDir(dict_file, .{ .custom = "share/zword" }, "zword.dict");
    b.getInstallStep().dependOn(&install_dict.step);
    const dict_step = b.step("dict", "Compile the dictionary");
    dict_step.dependOn(&install_dict.step);

    // -- Run / check ---------------------------------------------------------------
    const run_repl = b.addRunArtifact(repl);
    run_repl.addArg("--dict");
    run_repl.addFileArg(dict_file);
    run_repl.addPassthruArgs();
    run_repl.stdio = .inherit;
    b.step("repl", "Run the interactive engine shell").dependOn(&run_repl.step);

    const check = b.addRunArtifact(repl);
    check.addArg("--dict");
    check.addFileArg(dict_file);
    check.addArg("--check");
    check.expectExitCode(0);
    b.step("check", "Check first candidates against the real dictionary").dependOn(&check.step);

    const bench = b.addRunArtifact(repl);
    bench.addArg("--dict");
    bench.addFileArg(dict_file);
    bench.addArg("--bench");
    bench.stdio = .inherit;
    b.step("bench", "Time candidate lookup").dependOn(&bench.step);

    // -- Tests -------------------------------------------------------------------
    const test_step = b.step("test", "Run unit and C API tests");
    const unit = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("core/zword.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    test_step.dependOn(&b.addRunArtifact(unit).step);

    const capi_test = b.addExecutable(.{
        .name = "capi-test",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    capi_test.root_module.addCSourceFile(.{ .file = b.path("tests/capi_test.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    capi_test.root_module.addIncludePath(b.path("include"));
    capi_test.root_module.linkLibrary(lib_static);
    const run_capi = b.addRunArtifact(capi_test);
    run_capi.addFileArg(dict_file);
    run_capi.expectExitCode(0);
    test_step.dependOn(&run_capi.step);

    // -- Frontends ---------------------------------------------------------------
    if (build_ibus and os == .linux) {
        const dict_install_path = b.fmt("{s}/share/zword/zword.dict", .{sysprefix});
        const libexec = b.fmt("{s}/libexec", .{sysprefix});
        const ibus = b.addExecutable(.{
            .name = "ibus-engine-zword",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        ibus.root_module.addCSourceFile(.{ .file = b.path("frontends/ibus/engine.c"), .flags = &.{
            "-std=gnu11",
            "-Wall",
            "-Wextra",
            b.fmt("-DZWORD_DICT_PATH=\"{s}\"", .{dict_install_path}),
            b.fmt("-DZWORD_LIBEXECDIR=\"{s}\"", .{libexec}),
        } });
        ibus.root_module.addIncludePath(b.path("include"));
        ibus.root_module.linkLibrary(lib_static);
        ibus.root_module.linkSystemLibrary("ibus-1.0", .{});
        b.getInstallStep().dependOn(&b.addInstallArtifact(ibus, .{ .dest_dir = .{ .override = .{ .custom = "libexec" } } }).step);

        const xml = b.addWriteFiles().add("zword.xml", b.fmt(
            \\<?xml version="1.0" encoding="utf-8"?>
            \\<component>
            \\  <name>org.freedesktop.IBus.Zword</name>
            \\  <description>zword pinyin input method</description>
            \\  <exec>{s}/ibus-engine-zword --ibus</exec>
            \\  <version>0.1.0</version>
            \\  <license>MIT</license>
            \\  <homepage>https://github.com/pingg241/zword</homepage>
            \\  <textdomain>zword</textdomain>
            \\  <engines>
            \\    <engine>
            \\      <name>zword</name>
            \\      <language>zh_CN</language>
            \\      <license>MIT</license>
            \\      <longname>Zword 拼音</longname>
            \\      <description>zword pinyin input method</description>
            \\      <layout>us</layout>
            \\      <symbol>字</symbol>
            \\      <rank>50</rank>
            \\    </engine>
            \\  </engines>
            \\</component>
            \\
        , .{libexec}));
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(xml, .{ .custom = "share/ibus/component" }, "zword.xml").step);
    }

    if (os == .windows) addWindows(b, target, optimize, core, lib_static);
}

fn addWindows(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    core: *std.Build.Module,
    lib_static: *std.Build.Step.Compile,
) void {
    _ = b;
    _ = target;
    _ = optimize;
    _ = core;
    _ = lib_static;
}
