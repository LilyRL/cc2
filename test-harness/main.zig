const ArguementParser = @import("args");
const builtin = @import("builtin");
const lib = @import("cc2");
const std = @import("std");

const Stage = enum { lex, parse, validate, tacky, codegen, run };

const Options = struct {
    chapter: usize = 18,
    stage: Stage = .run,
    jobs: usize = 0,
    tests: []const u8 = "test-cases/tests",
    fuzz: usize = 0,

    pub const shorthands = .{
        .c = "chapter",
        .s = "stage",
        .j = "jobs",
    };
};

const Test = struct {
    const ShouldFail = enum { lex, parse, validate, no };
    should_fail: ShouldFail,
    required_libraries: []Library,
    path: []const u8,
    expected_result: u8,
    expected_stdout: []const u8 = "",
    requires_mathlib: bool = false,
    extra_credit: []const []const u8 = &.{},
    fuzz: bool = false,
    parent_path: []const u8 = "",
    fuzz_seed: u64 = 0,
};

const Library = struct {
    path: []const u8,
    ty: enum { c, assembly },
};

const SingleTestPayload = struct {
    path: []const u8,
    expected_result: u8,
    expected_stdout: []const u8,
    should_fail: Test.ShouldFail,
    requires_mathlib: bool,
    libraries: []const []const u8,
    stage: Stage,
    fuzz: bool = false,
    parent_path: []const u8 = "",
    fuzz_seed: u64 = 0,
};

const ThreadPool = struct {
    tests: []const Test,
    stage: Stage,
    next: std.atomic.Value(usize) = .init(0),
    failures: std.ArrayList(Failiure) = .empty,
    failures_mutex: std.Io.Mutex = .init,
    skipped: std.atomic.Value(usize) = .init(0),
    gpa: std.mem.Allocator,
    io: std.Io,
    exe_path: []const u8 = "",

    const Failiure = struct { i: usize, code: TestRunError };

    fn run(self: *ThreadPool, num_threads: usize) !void {
        if (num_threads == 0) return;

        const threads = try self.gpa.alloc(std.Thread, num_threads);
        defer self.gpa.free(threads);

        var spawned: usize = 0;
        errdefer for (threads[0..spawned]) |thread| thread.join();

        for (threads) |*thread| {
            thread.* = try std.Thread.spawn(.{}, ThreadPool.worker, .{self});
            spawned += 1;
        }

        for (threads) |thread| thread.join();

        var err_buffer: [1024]u8 = undefined;
        var buffered_err = std.Io.File.stderr().writer(self.io, &err_buffer);
        const stderr = &buffered_err.interface;
        defer stderr.flush() catch {};
        for (self.failures.items) |fail| {
            const failed_test = self.tests[fail.i];
            if (failed_test.fuzz) {
                try stderr.print("FAIL({s}): {s} (from {s}, seed 0x{x})\n", .{
                    @errorName(fail.code),
                    failed_test.path,
                    failed_test.parent_path,
                    failed_test.fuzz_seed,
                });
            } else {
                try stderr.print("FAIL({s}): {s}\n", .{ @errorName(fail.code), failed_test.path });
            }

            const source = std.Io.Dir.cwd().readFileAlloc(
                self.io,
                failed_test.path,
                self.gpa,
                .limited(1024 * 1024),
            ) catch null;
            if (source) |contents| {
                defer self.gpa.free(contents);
                try stderr.print("--- source: {s} ---\n{s}\n", .{ failed_test.path, contents });
            }
        }
    }

    fn worker(self: *ThreadPool) void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();

        while (true) {
            const i = self.next.fetchAdd(1, .monotonic);
            if (i >= self.tests.len) return;

            self.runTestIsolated(arena.allocator(), self.tests[i]) catch |err| {
                if (err == error.FuzzSkipped) {
                    _ = self.skipped.fetchAdd(1, .monotonic);
                } else {
                    self.failures_mutex.lockUncancelable(self.io);
                    defer self.failures_mutex.unlock(self.io);
                    const failiure: Failiure = .{ .code = err, .i = i };
                    self.failures.append(self.gpa, failiure) catch {};
                }
            };

            _ = arena.reset(.retain_capacity);
        }
    }

    const TestRunError = error{
        ExpectedCompileFailure,
        UnexpectedCompileFailure,
        ProgramDidNotExit,
        WrongExitCode,
        WrongStdout,
        UnexpectedStderr,
        OutOfMemory,
        TestPanicked,
        TestProcessError,
        FuzzSkipped,
        FuzzTimeout,
        FuzzOracleCompileFailure,
    } || std.process.RunError;

    fn runTestIsolated(self: *ThreadPool, arena: std.mem.Allocator, case: Test) TestRunError!void {
        const libraries = try arena.alloc([]const u8, case.required_libraries.len);
        for (case.required_libraries, 0..) |library, j| {
            libraries[j] = library.path;
        }

        const payload: SingleTestPayload = .{
            .path = case.path,
            .expected_result = case.expected_result,
            .expected_stdout = case.expected_stdout,
            .should_fail = case.should_fail,
            .requires_mathlib = case.requires_mathlib,
            .libraries = libraries,
            .stage = self.stage,
            .fuzz = case.fuzz,
            .parent_path = case.parent_path,
            .fuzz_seed = case.fuzz_seed,
        };
        const payload_json = try std.json.Stringify.valueAlloc(arena, payload, .{});
        const argv = [_][]const u8{ self.exe_path, "--_execute-single-test", payload_json };

        const output_path = try arena.print("{s}.output", .{case.path});
        defer std.Io.Dir.cwd().deleteFile(self.io, output_path) catch {};
        const assembly_path = try arena.print("{s}.s", .{case.path});
        defer std.Io.Dir.cwd().deleteFile(self.io, assembly_path) catch {};

        const result = std.process.run(self.gpa, self.io, .{
            .argv = &argv,
            .stdout_limit = .limited(64 * 1024),
            .stderr_limit = .limited(64 * 1024),
        }) catch |err| switch (err) {
            error.StreamTooLong => return error.TestPanicked,
            else => return err,
        };
        defer self.gpa.free(result.stdout);
        defer self.gpa.free(result.stderr);

        switch (result.term) {
            .exited => |code| {
                if (code == 0) return;
                return exitCodeToError(code);
            },
            else => return error.TestPanicked,
        }
    }

    fn runTest(self: *ThreadPool, arena: std.mem.Allocator, case: Test) TestRunError!void {
        if (case.fuzz) return self.runFuzzTest(arena, case);

        var args = lib.CompilerArgs{};
        args.input_path = case.path;
        args.output_path = try arena.print("{s}.output", .{case.path});
        args.assembly_path = try arena.print("{s}.s", .{case.path});

        defer std.Io.Dir.cwd().deleteFile(self.io, args.output_path) catch {};
        defer std.Io.Dir.cwd().deleteFile(self.io, args.assembly_path) catch {};

        applyStage(&args, self.stage);

        for (case.required_libraries) |library| {
            try args.linked.append(arena, library.path);
        }
        if (case.requires_mathlib) {
            try args.linked.append(arena, "-lm");
        }

        var stdout: std.Io.Writer.Discarding = .init(&.{});
        var stderr: std.Io.Writer.Discarding = .init(&.{});

        const expect_failure = if (shouldFailRank(case.should_fail)) |rank|
            rank <= stageRank(self.stage)
        else
            false;

        const compile_result = lib.harness.run(
            self.gpa,
            arena,
            self.io,
            args,
            &stdout.writer,
            &stderr.writer,
        );

        if (expect_failure) {
            if (compile_result) |_| {
                return error.ExpectedCompileFailure;
            } else |_| {
                return;
            }
        }

        compile_result catch {
            return error.UnexpectedCompileFailure;
        };

        if (self.stage != .run) return;

        const result = try std.process.run(self.gpa, self.io, .{
            .argv = &.{args.output_path},
        });

        defer self.gpa.free(result.stderr);
        defer self.gpa.free(result.stdout);

        const actual_result = switch (result.term) {
            .exited => |code| code,
            else => return error.ProgramDidNotExit,
        };

        if (actual_result != case.expected_result) {
            return error.WrongExitCode;
        }

        if (!std.mem.eql(u8, result.stdout, case.expected_stdout)) {
            return error.WrongStdout;
        }

        if (result.stderr.len != 0) {
            return error.UnexpectedStderr;
        }
    }

    const ExecResult = struct {
        term: std.process.Child.Term,
        stdout: []u8,
        stderr: []u8,
    };

    fn compileCc2(
        self: *ThreadPool,
        arena: std.mem.Allocator,
        source_path: []const u8,
        output_path: []const u8,
        assembly_path: []const u8,
        libraries: []const Library,
        requires_mathlib: bool,
    ) TestRunError!bool {
        var args = lib.CompilerArgs{};
        args.input_path = source_path;
        args.output_path = output_path;
        args.assembly_path = assembly_path;

        for (libraries) |library| {
            try args.linked.append(arena, library.path);
        }
        if (requires_mathlib) {
            try args.linked.append(arena, "-lm");
        }

        var stdout: std.Io.Writer.Discarding = .init(&.{});
        var stderr: std.Io.Writer.Discarding = .init(&.{});
        lib.harness.run(self.gpa, arena, self.io, args, &stdout.writer, &stderr.writer) catch return false;
        return true;
    }

    fn gccArgv(
        self: *ThreadPool,
        arena: std.mem.Allocator,
        source_path: []const u8,
        output_path: []const u8,
        libraries: []const Library,
        requires_mathlib: bool,
        sanitize: bool,
    ) !std.ArrayList([]const u8) {
        _ = self;
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.append(arena, "gcc");
        try argv.append(arena, "-std=c17");
        try argv.append(arena, "-pedantic-errors");
        try argv.append(arena, "-O0");
        if (sanitize) {
            try argv.append(arena, "-fsanitize=undefined");
            try argv.append(arena, "-fno-sanitize-recover=all");
        }
        try argv.append(arena, "-o");
        try argv.append(arena, output_path);
        try argv.append(arena, source_path);
        for (libraries) |library| try argv.append(arena, library.path);
        if (requires_mathlib) try argv.append(arena, "-lm");
        return argv;
    }

    fn compileGcc(
        self: *ThreadPool,
        arena: std.mem.Allocator,
        source_path: []const u8,
        output_path: []const u8,
        libraries: []const Library,
        requires_mathlib: bool,
        sanitize: bool,
    ) TestRunError!bool {
        const argv = try self.gccArgv(
            arena,
            source_path,
            output_path,
            libraries,
            requires_mathlib,
            sanitize,
        );
        const result = std.process.run(self.gpa, self.io, .{
            .argv = argv.items,
            .timeout = .{ .duration = .{ .raw = std.Io.Duration.fromSeconds(20), .clock = .awake } },
            .stdout_limit = .limited(64 * 1024),
            .stderr_limit = .limited(64 * 1024),
        }) catch |err| switch (err) {
            error.Timeout, error.StreamTooLong => return false,
            else => return err,
        };
        defer self.gpa.free(result.stdout);
        defer self.gpa.free(result.stderr);

        return switch (result.term) {
            .exited => |code| code == 0,
            else => false,
        };
    }

    fn runExecutable(
        self: *ThreadPool,
        executable_path: []const u8,
        timeout_seconds: i64,
    ) TestRunError!ExecResult {
        const result = std.process.run(self.gpa, self.io, .{
            .argv = &.{executable_path},
            .timeout = .{ .duration = .{
                .raw = std.Io.Duration.fromSeconds(timeout_seconds),
                .clock = .awake,
            } },
            .stdout_limit = .limited(1024 * 1024),
            .stderr_limit = .limited(1024 * 1024),
        }) catch |err| switch (err) {
            error.Timeout => return error.FuzzTimeout,
            error.StreamTooLong => return error.FuzzSkipped,
            else => return err,
        };
        return .{
            .term = result.term,
            .stdout = result.stdout,
            .stderr = result.stderr,
        };
    }

    fn runFuzzTest(self: *ThreadPool, arena: std.mem.Allocator, case: Test) TestRunError!void {
        const cc2_out = try arena.print("{s}.cc2", .{case.path});
        const gcc_out = try arena.print("{s}.gcc", .{case.path});
        const ubsan_out = try arena.print("{s}.ubsan", .{case.path});
        const orig_out = try arena.print("{s}.orig", .{case.path});
        const cc2_asm = try arena.print("{s}.s", .{cc2_out});
        const orig_asm = try arena.print("{s}.orig.s", .{orig_out});

        defer std.Io.Dir.cwd().deleteFile(self.io, cc2_out) catch {};
        defer std.Io.Dir.cwd().deleteFile(self.io, gcc_out) catch {};
        defer std.Io.Dir.cwd().deleteFile(self.io, ubsan_out) catch {};
        defer std.Io.Dir.cwd().deleteFile(self.io, orig_out) catch {};
        defer std.Io.Dir.cwd().deleteFile(self.io, cc2_asm) catch {};
        defer std.Io.Dir.cwd().deleteFile(self.io, orig_asm) catch {};

        const gcc_ok = try self.compileGcc(
            arena,
            case.path,
            gcc_out,
            case.required_libraries,
            case.requires_mathlib,
            false,
        );
        const cc2_ok = try self.compileCc2(
            arena,
            case.path,
            cc2_out,
            cc2_asm,
            case.required_libraries,
            case.requires_mathlib,
        );

        if (!cc2_ok) {
            if (!gcc_ok) return error.FuzzSkipped;

            // Don't report features the compiler didn't support before mutation.
            const original_ok = try self.compileCc2(
                arena,
                case.parent_path,
                orig_out,
                orig_asm,
                case.required_libraries,
                case.requires_mathlib,
            );
            if (!original_ok) return error.FuzzSkipped;
            return error.UnexpectedCompileFailure;
        }

        if (!gcc_ok) return error.FuzzOracleCompileFailure;

        // GCC is the oracle only for defined programs. Skip mutants where
        // UBSan finds undefined behavior.
        if (!try self.compileGcc(
            arena,
            case.path,
            ubsan_out,
            case.required_libraries,
            case.requires_mathlib,
            true,
        )) return error.FuzzSkipped;

        const ubsan_run = self.runExecutable(ubsan_out, 5) catch |err| switch (err) {
            error.FuzzTimeout => return error.FuzzSkipped,
            else => return err,
        };
        defer self.gpa.free(ubsan_run.stdout);
        defer self.gpa.free(ubsan_run.stderr);

        if (std.mem.indexOf(u8, ubsan_run.stderr, "runtime error:") != null or
            std.mem.indexOf(u8, ubsan_run.stderr, "UndefinedBehaviorSanitizer") != null or
            ubsan_run.term != .exited)
        {
            return error.FuzzSkipped;
        }

        const cc2_run = try self.runExecutable(cc2_out, 5);
        defer self.gpa.free(cc2_run.stdout);
        defer self.gpa.free(cc2_run.stderr);

        const gcc_run = try self.runExecutable(gcc_out, 5);
        defer self.gpa.free(gcc_run.stdout);
        defer self.gpa.free(gcc_run.stderr);

        const cc2_code = switch (cc2_run.term) {
            .exited => |code| code,
            else => return error.ProgramDidNotExit,
        };
        const gcc_code = switch (gcc_run.term) {
            .exited => |code| code,
            else => return error.FuzzSkipped,
        };

        if (cc2_code != gcc_code) return error.WrongExitCode;
        if (!std.mem.eql(u8, cc2_run.stdout, gcc_run.stdout)) return error.WrongStdout;
        if (!std.mem.eql(u8, cc2_run.stderr, gcc_run.stderr)) return error.UnexpectedStderr;
    }
};

fn errorToExitCode(err: ThreadPool.TestRunError) u8 {
    return switch (err) {
        error.ExpectedCompileFailure => 1,
        error.UnexpectedCompileFailure => 2,
        error.ProgramDidNotExit => 3,
        error.WrongExitCode => 4,
        error.WrongStdout => 5,
        error.UnexpectedStderr => 6,
        error.OutOfMemory => 7,
        error.TestPanicked => 8,
        error.TestProcessError => 9,
        error.FuzzSkipped => 11,
        error.FuzzTimeout => 12,
        error.FuzzOracleCompileFailure => 13,
        else => 10,
    };
}

fn exitCodeToError(code: u8) ThreadPool.TestRunError {
    return switch (code) {
        1 => error.ExpectedCompileFailure,
        2 => error.UnexpectedCompileFailure,
        3 => error.ProgramDidNotExit,
        4 => error.WrongExitCode,
        5 => error.WrongStdout,
        6 => error.UnexpectedStderr,
        7 => error.OutOfMemory,
        8 => error.TestPanicked,
        11 => error.FuzzSkipped,
        12 => error.FuzzTimeout,
        13 => error.FuzzOracleCompileFailure,
        else => error.TestProcessError,
    };
}

fn getSelfExePath(init: std.process.Init, arena: std.mem.Allocator) ![]const u8 {
    var args_iter = try init.minimal.args.iterateAllocator(init.gpa);
    defer args_iter.deinit();
    const argv0 = args_iter.next() orelse return try arena.dupe(u8, "cc2_test_harness");
    return try arena.dupe(u8, argv0);
}

fn runSingleTestIfRequested(init: std.process.Init, arena: std.mem.Allocator) !?u8 {
    var args_iter = try init.minimal.args.iterateAllocator(init.gpa);
    defer args_iter.deinit();
    _ = args_iter.skip();
    const marker = args_iter.next() orelse return null;
    if (!std.mem.eql(u8, marker, "--_execute-single-test")) return null;
    const payload_json = args_iter.next() orelse return 1;

    const payload = std.json.parseFromSliceLeaky(SingleTestPayload, arena, payload_json, .{}) catch return 1;

    const libraries = try arena.alloc(Library, payload.libraries.len);
    for (payload.libraries, 0..) |path, i| {
        libraries[i] = .{ .path = path, .ty = .c };
    }

    const case: Test = .{
        .should_fail = payload.should_fail,
        .required_libraries = libraries,
        .path = payload.path,
        .expected_result = payload.expected_result,
        .expected_stdout = payload.expected_stdout,
        .requires_mathlib = payload.requires_mathlib,
        .fuzz = payload.fuzz,
        .parent_path = payload.parent_path,
        .fuzz_seed = payload.fuzz_seed,
    };

    var pool = ThreadPool{
        .tests = &.{},
        .stage = payload.stage,
        .gpa = init.gpa,
        .io = init.io,
    };
    defer pool.failures.deinit(init.gpa);

    pool.runTest(arena, case) catch |err| return errorToExitCode(err);
    return 0;
}

fn applyStage(args: *lib.CompilerArgs, stage: Stage) void {
    switch (stage) {
        .lex => args.lex_only = true,
        .parse => args.parse_only = true,
        .validate => args.validate_only = true,
        .tacky => args.tacky_only = true,
        .codegen => args.codegen_only = true,
        .run => {},
    }
}

fn stageRank(stage: Stage) usize {
    return switch (stage) {
        .lex => 0,
        .parse => 1,
        .validate => 2,
        .tacky => 3,
        .codegen => 4,
        .run => 5,
    };
}

fn shouldFailRank(should_fail: Test.ShouldFail) ?usize {
    return switch (should_fail) {
        .lex => 0,
        .parse => 1,
        .validate => 2,
        .no => null,
    };
}

pub fn main(init: std.process.Init) anyerror!u8 {
    const arena = init.arena.allocator();

    if (try runSingleTestIfRequested(init, arena)) |code| return code;

    const self_exe_path = try getSelfExePath(init, arena);
    const options = ArguementParser.parseForCurrentProcess(Options, init, .print) catch return 1;
    defer options.deinit();

    const tests_path = try std.Io.Dir.path.resolveAlloc(arena, &.{options.options.tests});
    const max_chapter = options.options.chapter;
    const stage = options.options.stage;

    if (max_chapter < 1 or max_chapter > 18) {
        std.debug.print("chapter must be between 1 and 18.\n", .{});
        return 1;
    }

    if (options.options.fuzz != 0 and stage != .run) {
        std.debug.print("--fuzz requires --stage run\n", .{});
        return 1;
    }

    const collected_tests = try collectTests(arena, init.io, tests_path, max_chapter);
    const collected = if (options.options.fuzz != 0)
        try collectFuzzTests(arena, init.gpa, init.io, collected_tests.items, options.options.fuzz)
    else
        collected_tests;
    const tests = collected;
    if (tests.items.len == 0) {
        std.debug.print("no tests found\n", .{});
        return 1;
    }
    if (options.options.fuzz != 0) {
        std.debug.print("fuzzing {d} mutated test cases ({d} per test)\n", .{
            tests.items.len,
            options.options.fuzz,
        });
    }

    const cpu_count = std.Thread.getCpuCount() catch 1;
    const requested_jobs = if (options.options.jobs == 0) cpu_count else options.options.jobs;
    const num_threads = @min(requested_jobs, tests.items.len);

    var pool = ThreadPool{
        .tests = tests.items,
        .stage = stage,
        .gpa = init.gpa,
        .io = init.io,
        .exe_path = self_exe_path,
    };
    defer pool.failures.deinit(init.gpa);

    try pool.run(num_threads);

    const failed = pool.failures.items.len;
    const skipped = pool.skipped.load(.monotonic);
    std.debug.print("{d} tests, {d} passed, {d} skipped, {d} failed\n", .{
        tests.items.len,
        tests.items.len - failed - skipped,
        skipped,
        failed,
    });

    return if (failed == 0) 0 else 1;
}

fn collectTests(
    arena: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    max_chapter: usize,
) !std.ArrayList(Test) {
    var tests: std.ArrayList(Test) = .empty;
    errdefer tests.deinit(arena);

    for (1..max_chapter + 1) |chapter| {
        const dirname = try arena.print("{s}/chapter_{d}", .{ path, chapter });
        var dir = try std.Io.Dir.cwd().openDir(io, dirname, .{ .iterate = true });
        defer dir.close(io);

        var walker = try dir.walk(arena);
        defer walker.deinit();

        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".c")) continue;
            if (pathHasComponent(entry.path, "helper_libs")) continue;

            const full_path = try std.Io.Dir.path.join(arena, &.{ dirname, entry.path });
            const contents = try std.Io.Dir.cwd().readFileAlloc(io, full_path, arena, .unlimited);
            const manifest = try parseManifest(arena, contents);

            const should_fail = manifest.should_fail orelse determineShouldFail(entry.path);

            var libraries: std.ArrayList(Library) = .empty;
            for (manifest.required_libraries) |library_path| {
                try libraries.append(arena, .{
                    .path = try std.Io.Dir.path.join(arena, &.{ path, library_path }),
                    .ty = .c,
                });
            }
            for (manifest.assembly_libraries) |library_path| {
                try libraries.append(arena, .{
                    .path = try arena.print(
                        "{s}/{s}_{s}.s",
                        .{ path, library_path, assemblySuffix() },
                    ),
                    .ty = .assembly,
                });
            }

            if (pathHasComponent(entry.path, "libraries")) {
                const relative_path = try arena.print(
                    "chapter_{d}/{s}",
                    .{ chapter, entry.path },
                );
                const counterpart = if (std.mem.endsWith(u8, relative_path, "_client.c"))
                    try replaceSuffix(arena, relative_path, "_client.c", ".c")
                else
                    try replaceSuffix(arena, relative_path, ".c", "_client.c");

                try libraries.append(arena, .{
                    .path = try std.Io.Dir.path.join(arena, &.{ path, counterpart }),
                    .ty = .c,
                });
            }

            try tests.append(arena, .{
                .should_fail = should_fail,
                .required_libraries = try libraries.toOwnedSlice(arena),
                .path = full_path,
                .expected_result = manifest.expected_result,
                .expected_stdout = manifest.expected_stdout,
                .requires_mathlib = manifest.requires_mathlib,
                .extra_credit = manifest.extra_credit,
            });
        }
    }

    return tests;
}

const fuzz_root = "tmp/fuzz";
const fuzz_base_seed: u64 = 0x9e37_79b9_7f4a_7c15;

fn collectFuzzTests(
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    originals: []const Test,
    count: usize,
) !std.ArrayList(Test) {
    var result: std.ArrayList(Test) = .empty;
    errdefer result.deinit(arena);

    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, fuzz_root) catch {};
    try cwd.createDirPath(io, fuzz_root);

    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();

    var index: usize = 0;
    for (originals) |case| {
        if (case.should_fail != .no) continue;

        const source = cwd.readFileAlloc(io, case.path, arena, .unlimited) catch continue;

        for (0..count) |iteration| {
            const seed = fuzzSeed(case.path, iteration);
            const mutated = (mutateSource(
                scratch.allocator(),
                arena,
                gpa,
                io,
                source,
                case.path,
                seed,
            ) catch null) orelse {
                _ = scratch.reset(.retain_capacity);
                break;
            };
            _ = scratch.reset(.retain_capacity);

            const path = try arena.print("{s}/case_{d}.c", .{ fuzz_root, index });
            cwd.writeFile(io, .{ .sub_path = path, .data = mutated }) catch continue;

            try result.append(arena, .{
                .should_fail = .no,
                .required_libraries = case.required_libraries,
                .path = path,
                .expected_result = 0,
                .expected_stdout = "",
                .requires_mathlib = case.requires_mathlib,
                .extra_credit = case.extra_credit,
                .fuzz = true,
                .parent_path = case.path,
                .fuzz_seed = seed,
            });
            index += 1;
        }
    }

    return result;
}

fn fuzzSeed(source_path: []const u8, iteration: usize) u64 {
    var hasher = std.hash.Wyhash.init(fuzz_base_seed);
    hasher.update(source_path);
    hasher.update(std.mem.asBytes(&iteration));
    return hasher.final();
}

fn mutateSource(
    scratch: std.mem.Allocator,
    out_allocator: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    source: []const u8,
    source_path: []const u8,
    seed: u64,
) !?[]const u8 {
    var state = lib.State.init(gpa, scratch, io, .{});
    defer state.deinit();

    const file_id = try state.createFile(source, source_path, source_path);
    var tokens = try state.lex(file_id);
    defer tokens.deinit(gpa);

    var preprocessed = try state.preprocessTokens(tokens.items);
    defer preprocessed.deinit(gpa);

    var program = try state.parse(preprocessed.items);
    defer program.deinit();
    try state.runAnalysis(&program);

    var prng = std.Random.Xoshiro256.init(seed);
    const rng = prng.random();

    var out: std.ArrayList(u8) = .empty;
    var cursor: u64 = 0;
    var changed: usize = 0;

    for (tokens.items) |token| {
        switch (token.tag) {
            .literal => |constant| {
                const start = token.span.start;
                const end = token.span.end;
                if (start < cursor or end > source.len or start == end) continue;

                try out.appendSlice(out_allocator, source[@intCast(cursor)..@intCast(start)]);
                try out.appendSlice(out_allocator, try randomLiteral(out_allocator, rng, constant));
                cursor = end;
                changed += 1;
            },
            else => {},
        }
    }

    if (changed == 0) return null;
    try out.appendSlice(out_allocator, source[@intCast(cursor)..]);
    return try out.toOwnedSlice(out_allocator);
}

fn randomLiteral(
    allocator: std.mem.Allocator,
    rng: std.Random,
    constant: lib.Constant,
) ![]const u8 {
    const n = 1 + rng.uintLessThan(u32, 16);
    return switch (constant) {
        .int => std.fmt.allocPrint(allocator, "{d}", .{n}),
        .uint => std.fmt.allocPrint(allocator, "{d}u", .{n}),
        .long => std.fmt.allocPrint(allocator, "{d}l", .{n}),
        .ulong => std.fmt.allocPrint(allocator, "{d}ul", .{n}),
        .float => std.fmt.allocPrint(allocator, "{d}.25f", .{n}),
        .double => std.fmt.allocPrint(allocator, "{d}.25", .{n}),
    };
}

const Manifest = struct {
    should_fail: ?Test.ShouldFail = null,
    expected_result: u8 = 0,
    expected_stdout: []const u8 = "",
    requires_mathlib: bool = false,
    extra_credit: []const []const u8 = &.{},
    required_libraries: []const []const u8 = &.{},
    assembly_libraries: []const []const u8 = &.{},
};

fn parseManifest(arena: std.mem.Allocator, contents: []const u8) !Manifest {
    var manifest: Manifest = .{};

    var lines = std.mem.splitScalar(u8, contents, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        if (!std.mem.startsWith(u8, line, "//")) break;

        const comment = std.mem.trim(u8, line[2..], " \t");
        const colon = std.mem.findScalar(u8, comment, ':') orelse break;
        const key = std.mem.trim(u8, comment[0..colon], " \t");
        const value = std.mem.trim(u8, comment[colon + 1 ..], " \t");

        if (std.mem.eql(u8, key, "expected result")) {
            manifest.expected_result = try std.fmt.parseInt(u8, value, 10);
        } else if (std.mem.eql(u8, key, "expected stdout")) {
            manifest.expected_stdout = try parseJsonString(arena, value);
        } else if (std.mem.eql(u8, key, "should fail")) {
            manifest.should_fail = try parseShouldFail(value);
        } else if (std.mem.eql(u8, key, "required libraries")) {
            manifest.required_libraries = try parseList(arena, value);
        } else if (std.mem.eql(u8, key, "assembly libraries")) {
            manifest.assembly_libraries = try parseList(arena, value);
        } else if (std.mem.eql(u8, key, "requires mathlib")) {
            manifest.requires_mathlib = std.mem.eql(u8, value, "true");
        } else if (std.mem.eql(u8, key, "extra credit")) {
            manifest.extra_credit = try parseList(arena, value);
        } else {
            break;
        }
    }

    return manifest;
}

fn parseJsonString(arena: std.mem.Allocator, value: []const u8) ![]const u8 {
    return std.json.parseFromSliceLeaky([]const u8, arena, value, .{});
}

fn parseList(arena: std.mem.Allocator, value: []const u8) ![]const []const u8 {
    if (value.len == 0) return &.{};

    var items: std.ArrayList([]const u8) = .empty;
    errdefer items.deinit(arena);
    var iterator = std.mem.splitScalar(u8, value, ',');
    while (iterator.next()) |item| {
        try items.append(arena, std.mem.trim(u8, item, " \t"));
    }
    return items.toOwnedSlice(arena);
}

fn parseShouldFail(value: []const u8) !Test.ShouldFail {
    if (std.mem.eql(u8, value, "lex")) return .lex;
    if (std.mem.eql(u8, value, "parse")) return .parse;
    if (std.mem.eql(u8, value, "validate")) return .validate;
    if (std.mem.eql(u8, value, "no")) return .no;
    return error.InvalidShouldFail;
}

fn pathHasComponent(path: []const u8, component: []const u8) bool {
    var components = std.mem.splitScalar(u8, path, std.Io.Dir.path.sep);
    while (components.next()) |part| {
        if (std.mem.eql(u8, part, component)) return true;
    }
    return false;
}

fn replaceSuffix(
    allocator: std.mem.Allocator,
    path: []const u8,
    old_suffix: []const u8,
    new_suffix: []const u8,
) ![]const u8 {
    std.debug.assert(std.mem.endsWith(u8, path, old_suffix));
    return allocator.print(
        "{s}{s}",
        .{ path[0 .. path.len - old_suffix.len], new_suffix },
    );
}

fn assemblySuffix() []const u8 {
    return if (builtin.os.tag == .macos) "osx" else "linux";
}

fn determineShouldFail(path: []const u8) Test.ShouldFail {
    var components = std.mem.splitScalar(u8, path, std.Io.Dir.path.sep);
    while (components.next()) |component| {
        if (std.mem.eql(u8, component, "valid")) return .no;
        if (std.mem.eql(u8, component, "invalid_lex")) return .lex;
        if (std.mem.eql(u8, component, "invalid_parse")) return .parse;
        if (std.mem.startsWith(u8, component, "invalid_")) return .validate;
    }
    return .no;
}
