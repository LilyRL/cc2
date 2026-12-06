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

    var args = try attempt(
        "parse arguments",
        null,
        stderr,
        lib.CompilerArgs.parse(init.minimal.args, gpa, arena.allocator(), stdout, stderr),
    );
    defer args.deinit(gpa);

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
    try attempt("apply tacky transformations", &state, stderr, state.applyTackyTransformations(&tacky));
    defer tacky.deinit(gpa);

    var assembly = try attempt("lower to assembly", &state, stderr, state.lowerTacky(&tacky));
    defer assembly.deinit(gpa);
    try attempt("apply asm fixups", &state, stderr, state.asmFixups(&assembly));

    try attempt("write asm to file", &state, stderr, state.writeAsmToFile(&assembly, args.assembly_path));

    if (args.dont_assemble) return;

    try attempt("assemble with gcc", &state, stderr, assembleWithGcc(args, io, arena.allocator()));
}

fn assembleWithGcc(args: lib.CompilerArgs, io: std.Io, arena: std.mem.Allocator) !void {
    var args_required: usize = 0;
    args_required += 3; // "gcc" [assembly_path] -g
    args_required += args.linked.items.len;
    args_required += 2; // "-o" [output_path]
    if (args.generate_object) args_required += 1;

    var argv_buffer = try arena.alloc([]const u8, args_required);
    var argc: usize = 0;

    argv_buffer[argc] = "gcc";
    argc += 1;
    argv_buffer[argc] = args.assembly_path;
    argc += 1;
    argv_buffer[argc] = "-g";
    argc += 1;

    for (args.linked.items) |linked_library| {
        argv_buffer[argc] = linked_library;
        argc += 1;
    }

    if (args.generate_object) {
        argv_buffer[argc] = "-c";
        argc += 1;
    }

    argv_buffer[argc] = "-o";
    argc += 1;
    argv_buffer[argc] = args.output_path;
    argc += 1;

    var child = try std.process.spawn(io, .{ .argv = argv_buffer });
    defer child.kill(io);

    const term = try child.wait(io);

    if (!args.keep_intermediates) {
        removeIntermediates(io, args.assembly_path);
    }

    if (!term.success()) return error.AssemblyFailed;
}

fn removeIntermediates(io: std.Io, assembly_path: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    cwd.deleteFile(io, assembly_path) catch {};

    if (std.fs.path.dirname(assembly_path)) |dir| {
        if (dir.len != 0) cwd.deleteDir(io, dir) catch {
            // we dont want to delete it if it's nonempty
        };
    }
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
        error.AssemblyFailed => stderr.print("assembly/linking step (gcc) failed\n", .{}) catch {},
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
