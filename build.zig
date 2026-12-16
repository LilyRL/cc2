const std = @import("std");
const zlinter = @import("zlinter");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lint_cmd = b.step("lint", "Lint source code.");
    lint_cmd.dependOn(step: {
        var builder = zlinter.builder(b, .{});
        builder.addRule(.{ .builtin = .file_naming }, .{});
        builder.addRule(.{ .builtin = .switch_case_ordering }, .{});
        builder.addRule(.{ .builtin = .no_unused }, .{});
        builder.addRule(.{ .builtin = .no_deprecated }, .{});
        break :step builder.build();
    });

    const mod = b.addModule("cc2", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    const exe = b.addExecutable(.{
        .name = "cc2",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "cc2", .module = mod },
            },
        }),
    });

    const args = b.dependency("args", .{ .target = target, .optimize = optimize });

    const test_harness = b.addExecutable(.{
        .name = "cc2_test_harness",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test-harness/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "cc2", .module = mod },
                .{ .name = "args", .module = args.module("args") },
            },
        }),
    });

    const webui = b.dependency("zig_webui", .{
        .target = target,
        .optimize = optimize,
    }).module("webui");

    const debugger_module = b.createModule(.{
        .root_source_file = b.path("debugger/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "cc2", .module = mod },
            .{ .name = "webui", .module = webui },
        },
    });

    switch (target.result.os.tag) {
        .macos => {
            debugger_module.link_libc = true;
            debugger_module.linkSystemLibrary("objc", .{});
            for ([_][]const u8{ "Foundation", "AppKit", "WebKit" }) |framework|
                debugger_module.linkFramework(framework, .{});
        },
        .linux => debugger_module.link_libc = true,
        .windows => for ([_][]const u8{ "user32", "gdi32", "ole32", "kernel32", "dwmapi" }) |library|
            debugger_module.linkSystemLibrary(library, .{}),
        else => {},
    }

    const debugger = b.addExecutable(.{
        .name = "cc2_debugger",
        .root_module = debugger_module,
    });

    // This declares intent for the executable to be installed into the
    // install prefix when running `zig build` (i.e. when executing the default
    // step). By default the install prefix is `zig-out/` but can be overridden
    // by passing `--prefix` or `-p`.
    b.installArtifact(exe);
    b.installArtifact(test_harness);
    b.installArtifact(debugger);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const test_harness_step = b.step("compiler-tests", "Run the test harness");
    const test_harness_cmd = b.addRunArtifact(test_harness);
    test_harness_step.dependOn(&test_harness_cmd.step);
    test_harness_cmd.step.dependOn(b.getInstallStep());
    test_harness_cmd.addPassthruArgs();

    const debugger_step = b.step("debug", "Run the debugger");
    const debugger_cmd = b.addRunArtifact(debugger);
    debugger_step.dependOn(&debugger_cmd.step);
    debugger_cmd.step.dependOn(b.getInstallStep());
    debugger_cmd.addPassthruArgs();

    // Creates an executable that will run `test` blocks from the executable's
    // root module. Note that test executables only test one module at a time,
    // hence why we have to create two separate ones.
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    // A run step that will run the second test executable.
    const run_exe_tests = b.addRunArtifact(exe_tests);

    // A top level step for running all tests. dependOn can be called multiple
    // times and since the two run steps do not depend on one another, this will
    // make the two of them run in parallel.
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_exe_tests.step);

    // Just like flags, top level steps are also listed in the `--help` menu.
    //
    // The Zig build system is entirely implemented in userland, which means
    // that it cannot hook into private compiler APIs. All compilation work
    // orchestrated by the build system will result in other Zig compiler
    // subcommands being invoked with the right flags defined. You can observe
    // these invocations when one fails (or you pass a flag to increase
    // verbosity) to validate assumptions and diagnose problems.
    //
    // Lastly, the Zig build system is relatively simple and self-contained,
    // and reading its source code will allow you to master it.
}
