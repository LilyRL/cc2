const std = @import("std");
const Io = std.Io;

const lib = @import("cc2");

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;

    var out_buffer: [4096]u8 = undefined;
    var buffered_out = Io.File.stdout().writer(io, &out_buffer);
    const stdout = &buffered_out.interface;
    defer stdout.flush() catch {};

    var err_buffer: [1024]u8 = undefined;
    var buffered_err = Io.File.stderr().writer(io, &err_buffer);
    const stderr = &buffered_err.interface;
    defer stderr.flush() catch {};

    run(init, stdout, stderr) catch return 1;
    return 0;
}

fn run(init: std.process.Init, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !void {
    const gpa = init.gpa;
    const arena = init.arena;
    const io = init.io;

    const args = try attempt("parse arguments", null, stderr, lib.CompilerArgs.parse(init.minimal.args, gpa, stdout, stderr));

    var state = lib.State.init(gpa, arena.allocator(), io, args);
    defer state.deinit();

    const formatter = lib.ast.Formatter{ .state = &state };

    const file_id = try attempt("open input file", &state, stderr, state.openFile(args.input_path));

    var tokens = try attempt("lex file", &state, stderr, state.lex(file_id));
    defer tokens.deinit(gpa);

    if (args.lex_only) {
        try attempt("write tokens", &state, stderr, writeTokens(tokens.items, stdout, &state));
        return;
    }

    var preprocessed = try attempt("preprocess tokens", &state, stderr, state.preprocessTokens(tokens.items));
    defer preprocessed.deinit(gpa);

    var program = try attempt("parse file", &state, stderr, state.parse(preprocessed.items));
    if (args.parse_only) {
        try attempt("format AST", &state, stderr, formatter.formatProgram(&program, stdout));
        return;
    }

    try attempt("analyze program", &state, stderr, lib.analysis.runAnalysis(&program, &state));
    if (args.validate_only) {
        try attempt("format AST", &state, stderr, formatter.formatProgram(&program, stdout));
        return;
    }

    var tacky = try attempt("lower to tacky", &state, stderr, state.lowerAst(&program));
    defer tacky.deinit(gpa);

    var assembly = try attempt("lower to assembly", &state, stderr, state.lowerTacky(&tacky));
    defer assembly.deinit(gpa);
    try attempt("apply asm fixups", &state, stderr, state.asmFixups(&assembly));

    try attempt("write asm to file", &state, stderr, state.writeAsmToFile(&assembly, args.assembly_path));

    if (args.dont_assemble) return;
}

fn attempt(
    action: []const u8,
    state: ?*lib.State,
    stderr: *std.Io.Writer,
    result: anytype,
) error{Failed}!Payload(@TypeOf(result)) {
    return result catch |err| {
        reportError(action, err, state, stderr);
        return error.Failed;
    };
}

fn Payload(comptime T: type) type {
    return @typeInfo(T).error_union.payload;
}

fn reportError(action: []const u8, err: anyerror, state: ?*lib.State, stderr: *std.Io.Writer) void {
    switch (err) {
        error.Invalid => {
            if (state) |s| {
                for (s.diagnostics.diagnostics.items) |diagnostic| {
                    diagnostic.print(s, stderr) catch {};
                }
            } else {
                stderr.print("invalid {s}\n", .{action}) catch {};
            }
        },
        error.OutOfMemory => stderr.print("out of memory\n", .{}) catch {},
        error.InvalidArgs, error.HelpRequested => {},
        else => stderr.print("failed to {s}: {s}\n", .{ action, @errorName(err) }) catch {},
    }
}

fn writeTokens(tokens: []const lib.Token, writer: *std.Io.Writer, state: *lib.State) lib.WriterError!void {
    for (tokens) |token| {
        try token.fmt(writer, state);
        try writer.writeAll("\n");
    }
}
