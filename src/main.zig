const std = @import("std");
const Io = std.Io;

const lib = @import("cc2");

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const arena = init.arena;
    const io = init.io;

    var out_buffer: [4096]u8 = undefined;
    var buffered_out = Io.File.stdout().writer(io, &out_buffer);
    const stdout = &buffered_out.interface;
    defer stdout.flush() catch {};

    var err_buffer: [1024]u8 = undefined;
    var buffered_err = Io.File.stderr().writer(io, &err_buffer);
    const stderr = &buffered_err.interface;
    defer stderr.flush() catch {};

    const file_buffer = try arena.allocator().alloc(u8, 8192);

    const args = lib.CompilerArgs.parse(init.minimal.args, gpa, stdout, stderr) catch |e| {
        if (e == error.OutOfMemory) {
            stderr.print("out of memory\n", .{}) catch {};
        }
        return 1;
    };

    if (!createOutputDir(io, stderr)) {
        return 1;
    }

    var state = lib.State.init(gpa, arena.allocator());
    defer state.deinit();

    const src = try preprocessSource(args.input_path, arena.allocator(), io, stderr);
    const file_id = try state.createFile(src, args.input_path);
    var tokens = lexTokens(file_id, &state, stderr) orelse return 1;
    defer tokens.deinit(gpa);

    if (args.keep_intermediates) {
        writeTokensToFile(io, &args, file_buffer, tokens.items, &state) catch |e| {
            stderr.print("failed to write tokens to file: {}\n", .{e}) catch {};
            return 1;
        };
    }

    if (args.lex_only) {
        try writeTokens(tokens.items, stdout, &state);
        return 0;
    }

    const program = parseProgram(tokens.items, file_id, &state, stderr) orelse return 1;

    const formatter = lib.ast.Formatter{ .state = state };
    try formatter.formatProgram(
        &program,
        stdout,
    );

    return 0;
}

fn createOutputDir(io: std.Io, stderr: *std.Io.Writer) bool {
    const cwd = std.Io.Dir.cwd();
    const output_dir = "output";
    cwd.createDir(io, output_dir, .default_dir) catch |err| {
        if (err != error.PathAlreadyExists) {
            stderr.print("failed to create output directory: {}\n", .{err}) catch {};
            return false;
        }
    };
    return true;
}

const PreprocessError = error{ CouldNotRun, Failed };
fn preprocessSource(input_path: []const u8, alloc: std.mem.Allocator, io: std.Io, stderr: *std.Io.Writer) PreprocessError![]const u8 {
    const res = std.process.run(alloc, io, .{ .argv = &[_][]const u8{ "gcc", "-E", "-P", input_path } }) catch |e| {
        stderr.print("failed to run preprocessor: {}\n", .{e}) catch {};
        return PreprocessError.CouldNotRun;
    };

    const is_success = switch (res.term) {
        .exited => |code| code == 0,
        else => false,
    };

    if (!is_success) {
        stderr.print("GCC preprocess step failed:\n{s}", .{res.stderr}) catch {};
        return PreprocessError.Failed;
    }

    return res.stdout;
}

fn lexTokens(file_id: lib.FileId, state: *lib.State, stderr: *std.Io.Writer) ?std.ArrayList(lib.Token) {
    return state.lex(file_id) catch |e| switch (e) {
        error.Invalid => {
            for (state.diagnostics.diagnostics.items) |diagnostic| {
                diagnostic.print(state, stderr) catch {};
            }
            return null;
        },
        else => {
            stderr.print("failed to lex file: {}\n", .{e}) catch {};
            return null;
        },
    };
}

fn writeTokens(tokens: []const lib.Token, writer: *std.Io.Writer, state: *lib.State) lib.WriterError!void {
    for (tokens) |token| {
        try token.fmt(writer, state);
        try writer.writeAll("\n");
    }
}

fn writeTokensToFile(io: std.Io, args: *const lib.CompilerArgs, file_buffer: []u8, tokens: []lib.Token, state: *lib.State) !void {
    var output_file = try Io.Dir.cwd().createFile(io, args.tokens_path, .{});
    defer output_file.close(io);
    var output_writer = output_file.writer(io, file_buffer);
    defer output_writer.interface.flush() catch {};

    for (tokens) |token| {
        try token.fmt(&output_writer.interface, state);
        try output_writer.interface.writeAll("\n");
    }
}

fn parseProgram(tokens: []const lib.Token, file_id: lib.FileId, state: *lib.State, stderr: *std.Io.Writer) ?lib.ast.Program {
    return lib.parse(tokens, file_id, state) catch |e| switch (e) {
        error.Invalid => {
            for (state.diagnostics.diagnostics.items) |diagnostic| {
                diagnostic.print(state, stderr) catch {};
            }
            return null;
        },
        else => {
            stderr.print("failed to parse file: {}\n", .{e}) catch {};
            return null;
        },
    };
}
