const std = @import("std");
const lib = @import("cc2");
const main = @import("main.zig");

const max_compile_output = 64 * 1024;
const max_program_output = 1024 * 1024;

const CompilerResult = struct {
    stdout: []const u8,
    stderr: []const u8,
    output: []const u8,
};

const Failiure = struct {
    const Reason = enum {
        gcc_compile_failed,
        gcc_sanitize_compile_failed,
        cc2_compile_failed,
        output_mismatch,
    };

    source: []const u8,
    seed: u64,
    reason: Reason,
    gcc: CompilerResult,
    cc2: CompilerResult,
};

const Self = @This();

idx: std.atomic.Value(usize) = .init(0),
passed: std.atomic.Value(usize) = .init(0),
failed: std.atomic.Value(usize) = .init(0),
non_terminating: std.atomic.Value(usize) = .init(0),
undefined_behavior: std.atomic.Value(usize) = .init(0),
gpa: std.mem.Allocator,
num_runs: usize,
io: std.Io,

pub fn run(self: *Self, num_threads: usize) !void {
    std.debug.assert(num_threads != 0);

    const cwd = std.Io.Dir.cwd();
    const dir = try cwd.createDirPathOpen(self.io, "fuzzer_output", .{});
    const working_dir = try dir.createDirPathOpen(self.io, "working_directories", .{});

    defer dir.close(self.io);
    defer working_dir.close(self.io);

    var path_arena = std.heap.ArenaAllocator.init(self.gpa);
    defer path_arena.deinit();
    const path_alloc = path_arena.allocator();

    const threads = try self.gpa.alloc(std.Thread, num_threads);
    defer self.gpa.free(threads);

    var spawned: usize = 0;
    errdefer for (threads[0..spawned]) |thread| thread.join();

    for (threads, 0..) |*thread, i| {
        const dir_name = try std.fmt.allocPrint(path_alloc, "thread_{d}", .{i});
        const thread_dir = try working_dir.createDirPathOpen(self.io, dir_name, .{});
        const thread_path = try std.Io.Dir.path.join(path_alloc, &.{
            "fuzzer_output", "working_directories", dir_name,
        });

        thread.* = std.Thread.spawn(.{}, worker, .{ self, dir, thread_dir, thread_path }) catch |err| {
            thread_dir.close(self.io);
            return err;
        };
        spawned += 1;
    }

    for (threads) |thread| thread.join();

    const failed = self.failed.load(.monotonic);
    var summary_buffer: [256]u8 = undefined;
    const summary = try std.fmt.bufPrint(
        &summary_buffer,
        "done: {d} passed, {d} failed, {d} non-terminating, {d} undefined-behavior\n",
        .{
            self.passed.load(.monotonic),
            failed,
            self.non_terminating.load(.monotonic),
            self.undefined_behavior.load(.monotonic),
        },
    );
    const stdout = std.Io.File.stdout();
    try stdout.writeStreamingAll(self.io, summary);
}

fn writeResult(writer: *std.Io.Writer, name: []const u8, result: CompilerResult) !void {
    try writer.print("--- {s} compiler stdout ---\n{s}\n", .{ name, result.stdout });
    try writer.print("--- {s} compiler stderr ---\n{s}\n", .{ name, result.stderr });
    try writer.print("--- {s} program stdout ---\n{s}\n", .{ name, result.output });
}

fn worker(
    self: *Self,
    output_dir: std.Io.Dir,
    thread_dir: std.Io.Dir,
    thread_path: []const u8,
) !void {
    defer thread_dir.close(self.io);

    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();

    while (true) {
        const i = self.idx.fetchAdd(1, .monotonic);
        if (i >= self.num_runs) return;

        try self.testSeed(arena.allocator(), output_dir, thread_dir, thread_path);
        _ = arena.reset(.retain_capacity);
    }
}

fn testSeed(
    self: *Self,
    arena: std.mem.Allocator,
    output_dir: std.Io.Dir,
    thread_dir: std.Io.Dir,
    thread_path: []const u8,
) !void {
    var seed: u64 = undefined;
    self.io.random(std.mem.asBytes(&seed));

    var writer = std.Io.Writer.Allocating.init(arena);
    try main.randomProgram(arena, self.gpa, &writer.writer, seed);

    const dir_name = try self.gpa.print("seed_{d}", .{seed});
    defer self.gpa.free(dir_name);

    const test_dir = try thread_dir.createDirPathOpen(self.io, dir_name, .{});
    defer test_dir.close(self.io);

    {
        const file = try test_dir.createFile(self.io, "source.c", .{});
        defer file.close(self.io);
        try file.writeStreamingAll(self.io, writer.written());
    }

    const test_path = try std.Io.Dir.path.join(self.gpa, &.{ thread_path, dir_name });
    defer self.gpa.free(test_path);
    const source_path = try std.Io.Dir.path.join(self.gpa, &.{ test_path, "source.c" });
    defer self.gpa.free(source_path);
    const gcc_output_path = try std.Io.Dir.path.join(self.gpa, &.{ test_path, "gcc_output" });
    defer self.gpa.free(gcc_output_path);
    const gcc_sanitized_output_path = try std.Io.Dir.path.join(self.gpa, &.{ test_path, "gcc_sanitized_output" });
    defer self.gpa.free(gcc_sanitized_output_path);
    const cc2_output_path = try std.Io.Dir.path.join(self.gpa, &.{ test_path, "cc2_output" });
    defer self.gpa.free(cc2_output_path);
    const cc2_assembly_path = try std.Io.Dir.path.join(self.gpa, &.{ test_path, "cc2_output.s" });
    defer self.gpa.free(cc2_assembly_path);

    const gcc_compile = std.process.run(self.gpa, self.io, .{
        .argv = &.{ "gcc", source_path, "-o", gcc_output_path },
        .stdout_limit = .limited(max_compile_output),
        .stderr_limit = .limited(max_compile_output),
    }) catch |err| switch (err) {
        error.StreamTooLong => {
            try self.reportFailure(
                arena,
                output_dir,
                seed,
                .gcc_compile_failed,
                writer.written(),
                "",
                "gcc produced too much output\n",
                "",
                "",
                "",
                "",
            );
            return;
        },
        else => return err,
    };
    defer self.gpa.free(gcc_compile.stdout);
    defer self.gpa.free(gcc_compile.stderr);

    const gcc_compiled = switch (gcc_compile.term) {
        .exited => |code| code == 0,
        else => false,
    };
    // means the generator is faulty
    if (!gcc_compiled) {
        try self.reportFailure(
            arena,
            output_dir,
            seed,
            .gcc_compile_failed,
            writer.written(),
            gcc_compile.stdout,
            gcc_compile.stderr,
            "",
            "",
            "",
            "",
        );
        return;
    }

    const gcc_sanitized_compile = std.process.run(self.gpa, self.io, .{
        .argv = &.{
            "gcc",
            "-O0",
            "-g",
            "-fsanitize=undefined",
            "-fno-sanitize-recover=all",
            source_path,
            "-o",
            gcc_sanitized_output_path,
        },
        .stdout_limit = .limited(max_compile_output),
        .stderr_limit = .limited(max_compile_output),
    }) catch |err| switch (err) {
        error.StreamTooLong => {
            try self.reportFailure(
                arena,
                output_dir,
                seed,
                .gcc_sanitize_compile_failed,
                writer.written(),
                "",
                "gcc sanitizer build produced too much output\n",
                "",
                "",
                "",
                "",
            );
            return;
        },
        else => return err,
    };
    defer self.gpa.free(gcc_sanitized_compile.stdout);
    defer self.gpa.free(gcc_sanitized_compile.stderr);

    const gcc_sanitized_compiled = switch (gcc_sanitized_compile.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!gcc_sanitized_compiled) {
        try self.reportFailure(
            arena,
            output_dir,
            seed,
            .gcc_sanitize_compile_failed,
            writer.written(),
            gcc_sanitized_compile.stdout,
            gcc_sanitized_compile.stderr,
            "",
            "",
            "",
            "",
        );
        return;
    }

    const gcc_sanitized_run = switch (try self.runProgram(gcc_sanitized_output_path)) {
        .finished => |program_run| program_run,
        .non_terminating => {
            self.recordSkipped();
            return;
        },
    };
    defer self.gpa.free(gcc_sanitized_run.stdout);
    defer self.gpa.free(gcc_sanitized_run.stderr);
    if (hasUndefinedBehavior(gcc_sanitized_run.stderr)) {
        self.recordUndefinedBehavior();
        return;
    }

    var cc2_stdout = std.Io.Writer.Allocating.init(self.gpa);
    defer cc2_stdout.deinit();
    var cc2_stderr = std.Io.Writer.Allocating.init(self.gpa);
    defer cc2_stderr.deinit();

    var cc2_args: lib.CompilerArgs = .{};
    defer cc2_args.deinit(self.gpa);
    cc2_args.input_path = source_path;
    cc2_args.output_path = cc2_output_path;
    cc2_args.assembly_path = cc2_assembly_path;

    lib.harness.run(
        self.gpa,
        arena,
        self.io,
        cc2_args,
        &cc2_stdout.writer,
        &cc2_stderr.writer,
    ) catch {
        try self.reportFailure(
            arena,
            output_dir,
            seed,
            .cc2_compile_failed,
            writer.written(),
            gcc_compile.stdout,
            gcc_compile.stderr,
            "",
            cc2_stdout.written(),
            cc2_stderr.written(),
            "",
        );
        return;
    };

    const gcc_program_run = switch (try self.runProgram(gcc_output_path)) {
        .finished => |program_run| program_run,
        .non_terminating => {
            self.recordSkipped();
            return;
        },
    };
    defer self.gpa.free(gcc_program_run.stdout);
    defer self.gpa.free(gcc_program_run.stderr);
    const gcc_program_output = gcc_program_run.stdout;
    const cc2_program_run = switch (try self.runProgram(cc2_output_path)) {
        .finished => |program_run| program_run,
        .non_terminating => {
            self.recordSkipped();
            return;
        },
    };
    defer self.gpa.free(cc2_program_run.stdout);
    defer self.gpa.free(cc2_program_run.stderr);
    const cc2_program_output = cc2_program_run.stdout;

    if (!std.mem.eql(u8, gcc_program_output, cc2_program_output)) {
        try self.reportFailure(
            arena,
            output_dir,
            seed,
            .output_mismatch,
            writer.written(),
            gcc_compile.stdout,
            gcc_compile.stderr,
            gcc_program_output,
            cc2_stdout.written(),
            cc2_stderr.written(),
            cc2_program_output,
        );
        return;
    }

    _ = self.passed.fetchAdd(1, .monotonic);

    try thread_dir.deleteDir(self.io, dir_name);
}

fn recordSkipped(self: *Self) void {
    _ = self.non_terminating.fetchAdd(1, .monotonic);
}

fn recordUndefinedBehavior(self: *Self) void {
    _ = self.undefined_behavior.fetchAdd(1, .monotonic);
}

fn hasUndefinedBehavior(stderr: []const u8) bool {
    return std.mem.indexOf(u8, stderr, "runtime error:") != null or
        std.mem.indexOf(u8, stderr, "UndefinedBehaviorSanitizer") != null;
}

const ProgramRun = struct {
    stdout: []u8,
    stderr: []u8,
};

const ProgramOutcome = union(enum) {
    finished: ProgramRun,
    non_terminating,
};

fn runProgram(self: *Self, executable_path: []const u8) !ProgramOutcome {
    // alan turing reference
    const deadline = std.Io.Clock.Timestamp.fromNow(
        self.io,
        .{ .raw = std.Io.Duration.fromSeconds(1), .clock = .awake },
    );

    const result = std.process.run(self.gpa, self.io, .{
        .argv = &.{executable_path},
        .timeout = .{ .deadline = deadline },
        .stdout_limit = .limited(max_program_output),
        .stderr_limit = .limited(max_program_output),
    }) catch |err| switch (err) {
        error.Timeout, error.StreamTooLong => return .non_terminating,
        else => return err,
    };
    return .{ .finished = .{
        .stdout = result.stdout,
        .stderr = result.stderr,
    } };
}

fn reportFailure(
    self: *Self,
    arena: std.mem.Allocator,
    output_dir: std.Io.Dir,
    seed: u64,
    reason: Failiure.Reason,
    source: []const u8,
    gcc_stdout: []const u8,
    gcc_stderr: []const u8,
    gcc_output: []const u8,
    cc2_stdout: []const u8,
    cc2_stderr: []const u8,
    cc2_output: []const u8,
) !void {
    var contents = std.Io.Writer.Allocating.init(arena);
    var writer = &contents.writer;

    try writer.print("seed: {d}\nreason: {s}\n\n", .{ seed, @tagName(reason) });
    try writeResult(writer, "gcc", .{
        .stdout = gcc_stdout,
        .stderr = gcc_stderr,
        .output = gcc_output,
    });
    try writeResult(writer, "cc2", .{
        .stdout = cc2_stdout,
        .stderr = cc2_stderr,
        .output = cc2_output,
    });
    try writer.print("--- source ---\n{s}\n", .{source});

    var file_name_buffer: [64]u8 = undefined;
    const file_name = try std.fmt.bufPrint(&file_name_buffer, "failure_{d}.txt", .{seed});
    try output_dir.writeFile(self.io, .{
        .sub_path = file_name,
        .data = contents.written(),
    });
    _ = self.failed.fetchAdd(1, .monotonic);
}
