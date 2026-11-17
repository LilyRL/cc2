const std = @import("std");
const lib = @import("cc2");
const zgui = @import("zgui");
const harness = @import("harness.zig");

pub const State = struct {
    dockspace_id: u32,
    files: []lib.File,
    tokens: std.ArrayList(lib.Token),
    formatted_tokens: []FormattedToken,
    preprocessed_tokens: std.ArrayList(lib.Token),
    ast: lib.ast.Program,
    analysis: std.ArrayList(AnalysisStage),
    compiler_state: lib.State,
    symbols: lib.Symbols,

    line_height: f32,

    files_tab_state: struct { selected_file: usize },
    tokens_tab_state: struct { selected_token: ?*lib.Token },
    preprocessing_tab_state: struct { selected_token: ?*lib.Token },
    ast_tab_state: struct { selected: ?AstFragment },
    analysis_tab_state: struct { stage: usize, selected: ?AstFragment },

    fn deinit(self: *State) void {
        self.tokens.deinit(self.compiler_state.gpa);
        self.preprocessed_tokens.deinit(self.compiler_state.gpa);
        self.compiler_state.deinit();
        self.analysis.deinit(self.compiler_state.gpa);
    }
};

pub const AnalysisStage = struct {
    name: []const u8,
    program: lib.ast.Program,
};

const AstFragment = union(enum) {
    expr: *lib.ast.Expr,
    stmt: *lib.ast.Stmt,
    variable: *lib.ast.VariableDeclaration,
    func: *lib.ast.FunctionDeclaration,
};

const FormattedToken = struct {
    color: u32,
    str: [:0]const u8,
    ptr: *lib.Token,
    newlines_before: usize,
    whitespace_before: f32,
};

var state: State = .{
    .dockspace_id = 129873,
    // SAFETY: these are all overwritten in compile()
    .files = undefined,
    .tokens = undefined,
    .formatted_tokens = undefined,
    .preprocessed_tokens = undefined,
    .ast = undefined,
    .analysis = undefined,
    .compiler_state = undefined,
    .symbols = undefined,

    .line_height = 0.0,

    .files_tab_state = .{ .selected_file = 0 },
    .tokens_tab_state = .{ .selected_token = null },
    .preprocessing_tab_state = .{ .selected_token = null },
    .ast_tab_state = .{ .selected = null },
    .analysis_tab_state = .{ .stage = 0, .selected = null },
};

pub fn init(proc_init: std.process.Init) void {
    setupDocking();
    harness.compile(proc_init, &state) catch |e| {
        switch (e) {
            error.Invalid => {
                var err_buffer: [1024]u8 = undefined;
                var buffered_err = std.Io.File.stderr().writer(proc_init.io, &err_buffer);
                const stderr = &buffered_err.interface;
                defer stderr.flush() catch {};

                for (state.compiler_state.diagnostics.diagnostics.items) |diagnostic| {
                    diagnostic.print(&state.compiler_state, stderr) catch {};
                }

                return;
            },
            else => @panic(@errorName(e)),
        }
    };

    state.formatted_tokens = proc_init.arena.allocator().alloc(FormattedToken, state.tokens.items.len) catch @panic("out of memory");

    const space_size = zgui.calcTextSize(" ", .{});
    const space_width = space_size[0];
    state.line_height = space_size[1];

    var last_file: ?lib.FileId = null;
    var last_end: usize = 0;
    for (state.tokens.items, 0..) |*token, i| {
        const file_id = token.span.source.file_id;
        const file = state.files[file_id.raw];

        if (last_file == null or last_file.?.raw != file_id.raw) last_end = 0;
        last_file = file_id;

        var newlines_before: usize = 0;
        var whitespace_before: usize = 0;

        for (file.source[last_end..token.span.start]) |char| {
            switch (char) {
                '\n' => {
                    newlines_before += 1;
                    whitespace_before = 0;
                },
                '\r' => {},
                '\t' => whitespace_before += 4,
                ' ' => whitespace_before += 1,
                else => whitespace_before = 0,
            }
        }

        last_end = token.span.end;

        state.formatted_tokens[i] = .{
            .color = tokenColor(token.*),
            .str = tokenString(token.*, &state.compiler_state) catch @panic("out of memory"),
            .newlines_before = newlines_before,
            .whitespace_before = @as(f32, @floatFromInt(whitespace_before)) * space_width,
            .ptr = token,
        };
    }
}

fn setupDocking() void {
    const viewport = zgui.getMainViewport();

    _ = zgui.dockBuilderAddNode(state.dockspace_id, .{ .dock_space = true });
    _ = zgui.dockBuilderSetNodeSize(state.dockspace_id, viewport.getSize());

    var main_id = state.dockspace_id;
    const left_id = zgui.dockBuilderSplitNode(state.dockspace_id, .left, 0.25, null, &main_id);

    zgui.dockBuilderDockWindow("Files", main_id);
    zgui.dockBuilderDockWindow("Tokens", main_id);
    zgui.dockBuilderDockWindow("Inspector", left_id);
    zgui.dockBuilderFinish(state.dockspace_id);
}

pub fn update() bool {
    const viewport = zgui.getMainViewport();
    _ = zgui.dockSpaceOverViewport(state.dockspace_id, viewport, .{ .passthru_central_node = true });

    renderFileTab();
    renderTokenTab();

    return false;
}

fn renderFileTab() void {
    if (renderCurrentFile()) {
        renderFileInspector();
    }
}

fn renderCurrentFile() bool {
    const visible = zgui.begin("Files", .{});
    defer zgui.end();

    if (!visible) return false;

    const file = state.files[state.files_tab_state.selected_file];
    _ = zgui.beginChild("file_src", .{});
    defer zgui.endChild();

    zgui.text("{s}", .{file.source});

    return true;
}

fn renderFileInspector() void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    for (state.files, 0..) |file, i| {
        const name = zgui.formatZ("{s}", .{file.path});
        if (zgui.button(name, .{})) {
            state.files_tab_state.selected_file = i;
        }
    }
}

fn renderTokenTab() void {
    if (renderTokenList()) {
        renderTokenInspector();
    }
}

fn renderTokenList() bool {
    const visible = zgui.begin("Tokens", .{});
    defer zgui.end();

    if (!visible) return false;

    zgui.pushStyleColor4f(.{ .idx = .button, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    zgui.pushStyleColor4f(.{ .idx = .button_hovered, .c = .{ 1.0, 1.0, 1.0, 0.1 } });
    zgui.pushStyleColor4f(.{ .idx = .button_active, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    defer zgui.popStyleColor(.{ .count = 3 });

    zgui.pushStyleVar2f(.{ .idx = .frame_padding, .v = .{ 0, 0 } });
    defer zgui.popStyleVar(.{});

    for (state.formatted_tokens, 0..) |token, i| {
        if (i != 0) {
            if (token.newlines_before == 0) {
                zgui.sameLine(.{ .spacing = token.whitespace_before });
            } else {
                for (0..token.newlines_before) |_| {
                    zgui.dummy(.{ .w = token.whitespace_before, .h = state.line_height });
                }
                zgui.sameLine(.{ .spacing = 0 });
            }
        }

        zgui.pushStyleColor1u(.{ .idx = .text, .c = token.color });
        defer zgui.popStyleColor(.{});

        zgui.pushIntId(@intCast(i + 18972));
        defer zgui.popId();

        if (zgui.button(token.str, .{})) {
            state.tokens_tab_state.selected_token = token.ptr;
        }
    }

    return true;
}

fn renderTokenInspector() void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    if (state.tokens_tab_state.selected_token) |token| {
        zgui.text("{s}", .{@tagName(token.tag)});

        switch (token.tag) {
            .ident => |i| zgui.text("value = {s}", .{state.compiler_state.identifiers.get(i).?}),
            .literal => |v| zgui.text("value = {}", .{v}),
            .string => |s| zgui.text("value = \"{s}\"", .{s}),
            .directive => |directive| zgui.text("name = \"{s}\"\nargs = [{s}]", .{ state.compiler_state.identifiers.get(directive.name).?, directive.arguements }),
            else => {},
        }

        const file = state.compiler_state.files.get(token.span.source.file_id).?;
        zgui.text("This token originated in {s}", .{file.path});
        if (token.span.source.is_generated)
            zgui.text("This token is the result of macro expansion.", .{});
    } else {
        zgui.text("No token selected.", .{});
    }
}

fn zguiColor(c: u32) u32 {
    const r = (c >> 24) & 0xFF;
    const g = (c >> 16) & 0xFF;
    const b = (c >> 8) & 0xFF;
    const a = c & 0xFF;

    return (@as(u32, a) << 24) | (@as(u32, b) << 16) | (@as(u32, g) << 8) | r;
}

fn tokenColor(token: lib.Token) u32 {
    switch (token.tag) {
        .@"return", .@"if", .@"else", .goto, .do, .@"while", .@"for", .@"switch", .case, .default, .@"break", .@"continue", .static, .@"extern" => return zguiColor(0x7788AAFF),
        .open_paren, .close_paren, .open_brace, .close_brace, .semicolon, .tilde, .hyphen, .add, .asterisk, .slash, .percent, .ampersand, .caret, .pipe, .lshift, .rshift, .bang, .ampersand_ampersand, .pipe_pipe, .equal_equal, .bang_equal, .less_than, .less_equal, .greater_than, .greater_equal, .question_mark, .colon, .comma, .equal, .add_equal, .sub_equal, .mul_equal, .div_equal, .rem_equal, .bit_and_equal, .bit_xor_equal, .bit_or_equal, .lshift_equal, .rshift_equal, .increment, .decrement => return zguiColor(0x7A7A7AFF),
        .int, .long, .void, .float, .double, .signed, .unsigned => return zguiColor(0x679f68FF),
        .literal, .inf_float, .inf_double, .nan_float, .nan_double => return zguiColor(0xAAAAAAFF),
        .string => return zguiColor(0x708090FF),
        .directive => return zguiColor(0x6987c5FF),
        .ident => return zguiColor(0xCCCCCCFF),
    }
}

fn tokenString(self: lib.Token, compiler_state: *lib.State) lib.AllocError![:0]const u8 {
    if (!self.span.source.is_generated) {
        if (compiler_state.files.get(self.span.source.file_id)) |file| {
            const start: usize = @intCast(self.span.start);
            const end: usize = @intCast(self.span.end);

            if (start <= end and end <= file.source.len) {
                return compiler_state.arena.dupeSentinel(u8, file.source[start..end], 0);
            }
        }
    }

    return switch (self.tag) {
        .ident => |identifier| compiler_state.arena.dupeSentinel(u8, compiler_state.identifiers.get(identifier).?, 0),
        .literal => |constant| switch (constant) {
            .int => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .uint => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .long => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .ulong => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .float => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .double => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
        },
        .directive => |directive| compiler_state.arena.printSentinel("#{s}{s}", .{
            compiler_state.identifiers.get(directive.name).?,
            directive.arguements,
        }, 0),
        .string => |string| compiler_state.arena.printSentinel("\"{s}\"", .{string}, 0),
        .int => "int",
        .long => "long",
        .void => "void",
        .float => "float",
        .double => "double",
        .signed => "signed",
        .unsigned => "unsigned",

        .inf_float => "Inf_float",
        .inf_double => "Inf_double",
        .nan_float => "NaN_float",
        .nan_double => "NaN_double",

        .@"return" => "return",
        .@"if" => "if",
        .@"else" => "else",
        .goto => "goto",
        .do => "do",
        .@"while" => "while",
        .@"for" => "for",
        .@"switch" => "switch",
        .case => "case",
        .default => "default",
        .@"break" => "break",
        .@"continue" => "continue",
        .static => "static",
        .@"extern" => "extern",

        .open_paren => "(",
        .close_paren => ")",
        .open_brace => "{",
        .close_brace => "}",
        .semicolon => ";",
        .tilde => "~",
        .hyphen => "-",
        .add => "+",
        .asterisk => "*",
        .slash => "/",
        .percent => "%",
        .ampersand => "&",
        .caret => "^",
        .pipe => "|",
        .lshift => "<<",
        .rshift => ">>",
        .bang => "!",
        .ampersand_ampersand => "&&",
        .pipe_pipe => "||",
        .equal_equal => "==",
        .bang_equal => "!=",
        .less_than => "<",
        .less_equal => "<=",
        .greater_than => ">",
        .greater_equal => ">=",
        .question_mark => "?",
        .colon => ":",
        .comma => ",",

        .equal => "=",
        .add_equal => "+=",
        .sub_equal => "-=",
        .mul_equal => "*=",
        .div_equal => "/=",
        .rem_equal => "%=",
        .bit_and_equal => "&=",
        .bit_xor_equal => "^=",
        .bit_or_equal => "|=",
        .lshift_equal => "<<=",
        .rshift_equal => ">>=",
        .increment => "++",
        .decrement => "--",
    };
}

pub fn deinit() void {
    state.deinit();
}
