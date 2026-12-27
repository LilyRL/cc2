const std = @import("std");
const zlinter = @import("zlinter");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lint_cmd = b.step("lint", "Lint source code.");
    lint_cmd.dependOn(step: {
        var builder = zlinter.builder(b, .{});
        const rules: [13]zlinter.BuiltinLintRule = .{
            .function_naming,
            .file_naming,
            .import_ordering,
            .no_unused,
            .no_deprecated,
            .no_empty_block,
            .no_inferred_error_unions,
            .switch_case_ordering,
            .no_redundant_comptime,
            .require_errdefer_dealloc,
            .require_fmt,
            .no_global_vars,
            .build_zig_zon,
        };

        inline for (rules) |rule| {
            builder.addRule(.{ .builtin = rule }, .{});
        }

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

    const web_build = b.addSystemCommand(&.{ "npm", "run", "build" });
    web_build.setCwd(b.path("debugger/web"));

    const debugger = b.addExecutable(.{
        .name = "cc2_debugger",
        .root_module = debugger_module,
    });
    debugger.step.dependOn(&web_build.step);

    const lzgui_dep = b.dependency("lzgui", .{
        .target = target,
        .optimize = optimize,
    });
    const lzgui_mod = lzgui_dep.module("lzgui");
    const raylib_backend_mod = lzgui_dep.module("raylib_backend");
    raylib_backend_mod.addImport("lzgui", lzgui_mod);
    const raylib_dep = lzgui_dep.builder.dependency("raylib_zig", .{
        .target = target,
        .optimize = optimize,
    });
    const raylib_mod = raylib_dep.module("raylib");

    const debugger_utils_mod = b.createModule(.{
        .root_source_file = b.path("debugger/utils.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "cc2", .module = mod },
        },
    });

    const debugger2_module = b.createModule(.{
        .root_source_file = b.path("debugger2/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "cc2", .module = mod },
            .{ .name = "lzgui", .module = lzgui_mod },
            .{ .name = "raylib_backend", .module = raylib_backend_mod },
            .{ .name = "raylib", .module = raylib_mod },
            .{ .name = "debugger_utils", .module = debugger_utils_mod },
        },
    });

    const debugger2 = b.addExecutable(.{
        .name = "cc2_debugger2",
        .root_module = debugger2_module,
    });

    const install_exe = b.addInstallArtifact(exe, .{});
    const install_test_harness = b.addInstallArtifact(test_harness, .{});
    const install_debugger = b.addInstallArtifact(debugger, .{});
    const install_debugger2 = b.addInstallArtifact(debugger2, .{});

    b.getInstallStep().dependOn(&install_exe.step);
    b.getInstallStep().dependOn(&install_test_harness.step);
    b.getInstallStep().dependOn(&install_debugger.step);
    b.getInstallStep().dependOn(&install_debugger2.step);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(&install_exe.step);
    run_cmd.addPassthruArgs();

    const test_harness_step = b.step("compiler-tests", "Run the test harness");
    const test_harness_cmd = b.addRunArtifact(test_harness);
    test_harness_step.dependOn(&test_harness_cmd.step);
    test_harness_cmd.step.dependOn(&install_test_harness.step);
    test_harness_cmd.addPassthruArgs();

    const debugger_step = b.step("debug", "Run the debugger");
    const debugger_cmd = b.addRunArtifact(debugger);
    debugger_step.dependOn(&debugger_cmd.step);
    debugger_cmd.step.dependOn(&install_debugger.step);
    debugger_cmd.addPassthruArgs();

    const debugger2_step = b.step("debug2", "Run the lzgui debugger");
    const debugger2_cmd = b.addRunArtifact(debugger2);
    debugger2_step.dependOn(&debugger2_cmd.step);
    debugger2_cmd.step.dependOn(&install_debugger2.step);
    debugger2_cmd.addPassthruArgs();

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
