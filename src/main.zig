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

    var state = lib.State.init(gpa, arena.allocator(), io);
    defer state.deinit();

    const file_id = try state.openFile(args.input_path);
    var tokens = lexTokens(file_id, &state, stderr) orelse return 1;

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

    var preprocessed = state.preprocessTokens(tokens.items) catch |e| switch (e) {
        error.Invalid => {
            for (state.diagnostics.diagnostics.items) |diagnostic| {
                diagnostic.print(&state, stderr) catch {};
            }
            return 1;
        },
        else => {
            stderr.print("failed to preprocess tokens: {}\n", .{e}) catch {};
            return 1;
        },
    };

    tokens.deinit(gpa);

    var program = parseProgram(preprocessed.items, &state, stderr) orelse return 1;
    preprocessed.deinit(gpa);

    if (args.parse_only) {
        const formatter = lib.ast.Formatter{ .state = &state };
        try formatter.formatProgram(
            &program,
            stdout,
        );

        return 0;
    }

    const result = lib.analysis.runAnalysis(&program, &state);

    if (result == lib.analysis.Error.Invalid) {
        for (state.diagnostics.diagnostics.items) |diagnostic| {
            diagnostic.print(&state, stderr) catch {};
        }
    }

    if (args.validate_only) {
        const formatter = lib.ast.Formatter{ .state = &state };
        try formatter.formatProgram(
            &program,
            stdout,
        );

        return 0;
    }

    var tacky = try state.lowerAst(&program);
    defer tacky.deinit(gpa);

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

const WriteTokensError = lib.WriterError || std.Io.File.OpenError;
fn writeTokensToFile(io: std.Io, args: *const lib.CompilerArgs, file_buffer: []u8, tokens: []lib.Token, state: *lib.State) WriteTokensError!void {
    var output_file = try Io.Dir.cwd().createFile(io, args.tokens_path, .{});
    defer output_file.close(io);
    var output_writer = output_file.writer(io, file_buffer);
    defer output_writer.interface.flush() catch {};

    for (tokens) |token| {
        try token.fmt(&output_writer.interface, state);
        try output_writer.interface.writeAll("\n");
    }
}

fn parseProgram(tokens: []const lib.Token, state: *lib.State, stderr: *std.Io.Writer) ?lib.ast.Program {
    return state.parse(tokens) catch |e| switch (e) {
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
