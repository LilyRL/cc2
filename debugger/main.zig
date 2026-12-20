const lib = @import("cc2");
const std = @import("std");
const utils = @import("utils.zig");
const webui = @import("webui");

const Io = std.Io;

const html = @embedFile("web/dist/index.html");

const State = struct {
    stages: std.ArrayList(Stage),
    stages_json: []u8,

    compiler_state: lib.State,
    compiler_initialized: bool,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    io: std.Io,
    args: std.process.Args,

    pub fn new(init: std.process.Init) State {
        const io = init.io;

        var out_buffer: [4096]u8 = undefined;
        var buffered_out = Io.File.stdout().writer(io, &out_buffer);
        const stdout = &buffered_out.interface;
        defer stdout.flush() catch {};

        var err_buffer: [1024]u8 = undefined;
        var buffered_err = Io.File.stderr().writer(io, &err_buffer);
        const stderr = &buffered_err.interface;
        defer stderr.flush() catch {};

        var self = State{
            .stages = std.ArrayList(Stage).empty,
            .stages_json = undefined,
            .compiler_state = undefined,
            .compiler_initialized = false,
            .gpa = init.gpa,
            .arena = init.arena.allocator(),
            .io = io,
            .args = init.minimal.args,
        };

        self.runCompiler(stdout, stderr) catch |e| {
            var error_message = std.Io.Writer.Allocating.init(self.gpa);
            defer error_message.deinit();

            switch (e) {
                error.Invalid => {
                    if (self.compiler_initialized) {
                        for (self.compiler_state.diagnostics.diagnostics.items) |diagnostic| {
                            diagnostic.print(&self.compiler_state, &error_message.writer) catch {};
                        }
                    }
                    if (error_message.written().len == 0) {
                        error_message.writer.print("Error: {s}\n", .{@errorName(e)}) catch {};
                    }
                },
                else => |err| {
                    error_message.writer.print("Error: {s}\n", .{@errorName(err)}) catch {};
                },
            }

            const message = self.arena.dupe(u8, error_message.written()) catch "out of memory";
            self.stages.append(self.gpa, .{ .failiure = message }) catch {};
        };

        self.stages_json = std.json.Stringify.valueAlloc(self.gpa, self.stages.items, .{}) catch @panic("out of memory");

        return self;
    }

    fn deinit(self: *State) void {
        self.stages.deinit(self.gpa);
        self.gpa.free(self.stages_json);
        if (self.compiler_initialized) {
            self.compiler_state.deinit();
        }
    }

    fn runCompiler(self: *State, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !void {
        var args = try lib.CompilerArgs.parse(self.args, self.gpa, self.arena, stdout, stderr);
        defer args.deinit(self.gpa);

        self.compiler_state = lib.State.init(self.gpa, self.arena, self.io, args);
        self.compiler_initialized = true;
        const state = &self.compiler_state;

        const file_id = try state.openFile(args.input_path);

        var tokens = try state.lex(file_id);
        defer tokens.deinit(self.gpa);

        var preprocessed = try state.preprocessTokens(tokens.items);
        defer preprocessed.deinit(self.gpa);

        for (state.files.list.items) |*file| {
            try self.stages.append(self.gpa, Stage.file(file, self.arena));
        }
        try self.stages.append(self.gpa, Stage.tokens(tokens.items, "tokens", state, self.arena));
        try self.stages.append(self.gpa, Stage.tokens(preprocessed.items, "preprocessed", state, self.arena));

        const parsed = try state.parse(preprocessed.items);
        const parsed_ptr = try self.arena.create(lib.ast.Program);
        parsed_ptr.* = parsed;
        try self.stages.append(self.gpa, Stage.ast(parsed_ptr, "parsed", state, self.arena, false));
        var final_ast = parsed_ptr;
        var types_checked = false;

        for (lib.analysis.stages) |analysis_stage| {
            var new_program = try utils.cloneProgram(final_ast, self.arena);
            errdefer new_program.deinit();
            try analysis_stage.run(&new_program, state);
            if (analysis_stage.run == lib.analysis.checkAllTypes) types_checked = true;

            if (!state.diagnostics.isEmpty()) {
                return error.Invalid;
            }

            const program_ptr = try self.arena.create(lib.ast.Program);
            program_ptr.* = new_program;
            try self.stages.append(self.gpa, Stage.ast(program_ptr, analysis_stage.name, state, self.arena, types_checked));
            final_ast.deinit();
            final_ast = program_ptr;
        }

        const lowered_tacky = try state.lowerAst(final_ast);
        final_ast.deinit();
        const lowered_tacky_ptr = try self.arena.create(lib.tacky.Program);
        lowered_tacky_ptr.* = lowered_tacky;
        try self.stages.append(self.gpa, Stage.tacky(lowered_tacky_ptr, "lowered ast", state, self.arena));
        var final_tacky = lowered_tacky_ptr;

        for (lib.tacky.transformations.stages) |tacky_stage| {
            var new_program = try utils.cloneTackyProgram(final_tacky, self.gpa);
            errdefer new_program.deinit(self.gpa);
            try tacky_stage.run(&new_program, state);
            const program_ptr = try self.arena.create(lib.tacky.Program);
            program_ptr.* = new_program;
            try self.stages.append(self.gpa, Stage.tacky(program_ptr, tacky_stage.name, state, self.arena));
            final_tacky.deinit(self.gpa);
            final_tacky = program_ptr;
        }

        const lowered_assembly = try state.lowerTacky(final_tacky);
        final_tacky.deinit(self.gpa);
        const lowered_assembly_ptr = try self.arena.create(lib.assembly.Program);
        lowered_assembly_ptr.* = lowered_assembly;
        try self.stages.append(self.gpa, Stage.assembly(lowered_assembly_ptr, "lowered tacky", state, self.arena));
        var final_assembly = lowered_assembly_ptr;

        for (lib.assembly.fixups.stages) |assembly_stage| {
            var new_program = try utils.cloneAssemblyProgram(final_assembly, self.gpa);
            errdefer new_program.deinit(self.gpa);
            for (new_program.functions.items) |*function| {
                try assembly_stage.run(function, state);
            }
            const program_ptr = try self.arena.create(lib.assembly.Program);
            program_ptr.* = new_program;
            try self.stages.append(self.gpa, Stage.assembly(program_ptr, assembly_stage.name, state, self.arena));
            final_assembly.deinit(self.gpa);
            final_assembly = program_ptr;
        }
        final_assembly.deinit(self.gpa);
    }
};

const Stage = union(enum) {
    success: struct {
        name: []const u8,
        syntax: []const utils.Element,
        newlines: usize,
    },
    // error message
    failiure: []const u8,

    fn makeSuccess(name: []const u8, syntax: []const utils.Element) Stage {
        var newlines: usize = 0;
        for (syntax) |element| {
            switch (element) {
                .newlines => |count| newlines += count,
                else => {},
            }
        }
        return .{ .success = .{ .name = name, .syntax = syntax, .newlines = newlines } };
    }

    fn file(file_obj: *lib.File, arena: std.mem.Allocator) Stage {
        const syntax = utils.formatFile(file_obj, arena) catch
            return .{ .failiure = "out of memory" };
        return Stage.makeSuccess(file_obj.path, syntax);
    }

    fn tokens(token_list: []lib.Token, name: []const u8, state: *const lib.State, arena: std.mem.Allocator) Stage {
        const syntax = utils.formatTokens(token_list, state, arena) catch
            return .{ .failiure = "out of memory" };
        return Stage.makeSuccess(name, syntax);
    }

    fn ast(program: *const lib.ast.Program, name: []const u8, state: *const lib.State, arena: std.mem.Allocator, include_types: bool) Stage {
        const syntax = utils.formatAst(program, state, arena, include_types) catch
            return .{ .failiure = "out of memory" };
        return Stage.makeSuccess(name, syntax);
    }

    fn tacky(program: *const lib.tacky.Program, name: []const u8, state: *const lib.State, arena: std.mem.Allocator) Stage {
        const syntax = utils.formatTacky(program, state, arena) catch
            return .{ .failiure = "out of memory" };
        return Stage.makeSuccess(name, syntax);
    }

    fn assembly(program: *const lib.assembly.Program, name: []const u8, state: *const lib.State, arena: std.mem.Allocator) Stage {
        const syntax = utils.formatAssembly(program, state, arena) catch
            return .{ .failiure = "out of memory" };
        return Stage.makeSuccess(name, syntax);
    }
};

fn webGetStages(call: *webui.Call, ptr: ?*anyopaque) !void {
    const state: *State = @ptrCast(@alignCast(ptr.?));
    try call.reply(state.stages_json);
}

pub fn main(init: std.process.Init) anyerror!void {
    var state: State = .new(init);
    defer state.deinit();

    var app = webui.App.init(init.gpa, .{
        .limits = .{ .max_ws_message_size = 64 << 20 },
    });
    defer app.deinit();
    const window = try app.createWindow(.{ .content = .{ .html = html } });
    try window.bind(init.io, "getStages", webGetStages, &state);

    var running = try app.start(init.io);
    defer running.stop() catch {};
    try window.open(init.io, &running);
    try running.wait();
}
