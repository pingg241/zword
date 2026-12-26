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
    if (os == .windows) {
        // Windows packages keep everything in one folder (see install.bat).
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(dict_file, .bin, "zword.dict").step);
    }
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

    // -- Engine server (the Windows text service talks to it) ----------------------
    const server = b.addExecutable(.{
        .name = "zword-server",
        .root_module = b.createModule(.{
            .root_source_file = b.path("frontends/windows-tsf/server/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = os != .windows,
            .imports = &.{.{ .name = "zword", .module = core }},
        }),
    });
    if (os == .windows) server.subsystem = .windows;
    b.installArtifact(server);

    if (os == .linux) {
        const proto = b.addExecutable(.{
            .name = "protocol-test",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libcpp = true,
            }),
        });
        proto.root_module.addCSourceFile(.{ .file = b.path("tests/protocol_test.cpp"), .flags = &.{ "-std=c++17", "-Wall", "-Wextra", "-Werror" } });
        proto.root_module.addIncludePath(b.path("frontends/windows-tsf/tip"));
        const run_proto = b.addRunArtifact(proto);
        run_proto.addArtifactArg(server);
        run_proto.addFileArg(dict_file);
        run_proto.expectExitCode(0);
        test_step.dependOn(&run_proto.step);
    }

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
    _ = core;
    _ = lib_static;
    // The TSF text service. It does not link the engine: it talks to
    // zword-server over a named pipe (frontends/windows-tsf/PROTOCOL.md).
    const tip = b.addLibrary(.{
        // 32-bit applications need a 32-bit DLL; install.bat registers both.
        .name = if (target.result.cpu.arch == .x86) "zword_tsf32" else "zword_tsf",
        .linkage = .dynamic,
        .win32_module_definition = b.path("frontends/windows-tsf/tip/zword_tsf.def"),
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .link_libcpp = true,
        }),
    });
    tip.root_module.addCSourceFiles(.{
        .root = b.path("frontends/windows-tsf/tip"),
        .files = &.{ "dllmain.cpp", "text_service.cpp", "candidate_window.cpp" },
        .flags = &.{ "-std=c++17", "-Wall", "-Wextra", "-fno-exceptions", "-DUNICODE", "-D_UNICODE" },
    });
    tip.root_module.addIncludePath(b.path("include"));
    for ([_][]const u8{ "ole32", "oleaut32", "uuid", "advapi32", "user32", "gdi32" }) |l|
        tip.root_module.linkSystemLibrary(l, .{});
    b.installArtifact(tip);

    // Pipe test: starts zword-server through the same client code the DLL
    // uses. Runs on Windows or under Wine.
    const pipe_test = b.addExecutable(.{
        .name = "pipe-test",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .link_libcpp = true,
        }),
    });
    pipe_test.root_module.addCSourceFile(.{ .file = b.path("tests/pipe_test.cpp"), .flags = &.{ "-std=c++17", "-Wall", "-Wextra", "-DUNICODE", "-D_UNICODE" } });
    pipe_test.root_module.addIncludePath(b.path("frontends/windows-tsf/tip"));
    pipe_test.root_module.linkSystemLibrary("advapi32", .{});
    pipe_test.mingw_unicode_entry_point = true;
    b.installArtifact(pipe_test);

    // Typing test: needs the DLL registered (see .github/workflows/ci.yml).
    const tsf_test = b.addExecutable(.{
        .name = "tsf-test",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .link_libcpp = true,
        }),
    });
    tsf_test.root_module.addCSourceFile(.{ .file = b.path("tests/tsf_test.cpp"), .flags = &.{ "-std=c++17", "-Wall", "-Wextra", "-DUNICODE", "-D_UNICODE" } });
    tsf_test.root_module.addIncludePath(b.path("frontends/windows-tsf/tip"));
    for ([_][]const u8{ "ole32", "uuid", "user32" }) |l| tsf_test.root_module.linkSystemLibrary(l, .{});
    tsf_test.mingw_unicode_entry_point = true;
    tsf_test.subsystem = .console;
    b.installArtifact(tsf_test);

    b.installFile("frontends/windows-tsf/install.bat", "bin/install.bat");
    b.installFile("frontends/windows-tsf/uninstall.bat", "bin/uninstall.bat");
}
