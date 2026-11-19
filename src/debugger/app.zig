const std = @import("std");
const lib = @import("cc2");
const zgui = @import("zgui");
const harness = @import("harness.zig");

pub const SourceRange = struct {
    start: usize,
    end: usize,
    span: lib.Span,
};

pub const State = struct {
    dockspace_id: u32,
    compiler_state: lib.State,
    symbols: lib.Symbols,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,

    line_height: f32,
    space_width: f32,

    files: struct {
        selected: usize,
        list: []lib.File,
    },
    tokens: struct {
        selected: ?*lib.Token,
        list: std.ArrayList(lib.Token),
        formatted: []FormattedToken,
    },
    preprocessed: struct {
        selected: ?*lib.Token,
        tokens: std.ArrayList(lib.Token),
        formatted: []FormattedToken,
    },
    parsed: struct {
        selected: ?AstFragment,
        program: lib.ast.Program,
    },
    analysis: struct {
        selected_stage: usize,
        selected_fragment: ?AstFragment,
        stages: std.ArrayList(AnalysisStage),
    },

    fn deinit(self: *State) void {
        self.tokens.list.deinit(self.gpa);
        self.preprocessed.tokens.deinit(self.gpa);
        self.compiler_state.deinit();
        self.analysis.stages.deinit(self.gpa);
    }
};

pub const AnalysisStage = struct {
    name: []const u8,
    program: lib.ast.Program,
    normalised_source: []const u8 = "",
};

pub const AstFragment = union(enum) {
    expr: *lib.ast.Expr,
    stmt: *lib.ast.Stmt,
    variable: *lib.ast.VariableDeclaration,
    func: *lib.ast.FunctionDeclaration,

    pub fn id(self: AstFragment) i32 {
        const ptr: *void = switch (self) {
            .expr => |e| @ptrCast(e),
            .stmt => |s| @ptrCast(s),
            .variable => |v| @ptrCast(v),
            .func => |f| @ptrCast(f),
        };

        return @intCast(@intFromPtr(ptr) % std.math.maxInt(i32));
    }
};

const FormattedToken = struct {
    color: u32,
    str: [:0]const u8,
    ptr: *lib.Token,
    newlines_before: usize,
    whitespace_before: f32,
};

pub var state: State = .{
    .dockspace_id = 129873,
    // SAFETY: these are all overwritten in compile()
    .compiler_state = undefined,
    .symbols = undefined,
    .gpa = undefined,
    .arena = undefined,

    .line_height = 0.0,
    .space_width = 0.0,

    .files = .{ .selected = 0, .list = undefined },
    .tokens = .{ .selected = null, .formatted = undefined, .list = undefined },
    .preprocessed = .{ .selected = null, .formatted = undefined, .tokens = undefined },
    .parsed = .{
        .selected = null,
        .program = undefined,
    },
    .analysis = .{ .selected_stage = 0, .selected_fragment = null, .stages = undefined },
};

pub fn init(proc_init: std.process.Init) void {
    state.gpa = proc_init.gpa;
    state.arena = proc_init.arena.allocator();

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

    const space_size = zgui.calcTextSize(" ", .{});
    state.line_height = space_size[1];
    state.space_width = space_size[0];

    state.tokens.formatted = formatTokenList(state.tokens.list.items);
    state.preprocessed.formatted = formatTokenList(state.preprocessed.tokens.items);
}

fn formatTokenList(tokens: []lib.Token) []FormattedToken {
    const output = state.compiler_state.arena.alloc(FormattedToken, tokens.len) catch @panic("out of memory");

    var last_file: ?lib.FileId = null;
    var last_end: usize = 0;
    for (tokens, 0..) |*token, i| {
        const file_id = token.span.source.file_id;
        const file = state.files.list[file_id.raw];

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
                else => whitespace_before += 1,
            }
        }

        last_end = token.span.end;

        output[i] = .{
            .color = tokenColor(token.*),
            .str = tokenString(token.*, &state.compiler_state) catch @panic("out of memory"),
            .newlines_before = newlines_before,
            .whitespace_before = @as(f32, @floatFromInt(whitespace_before)) * state.space_width,
            .ptr = token,
        };
    }

    return output;
}

fn setupDocking() void {
    const viewport = zgui.getMainViewport();

    _ = zgui.dockBuilderAddNode(state.dockspace_id, .{ .dock_space = true });
    _ = zgui.dockBuilderSetNodeSize(state.dockspace_id, viewport.getSize());

    var main_id = state.dockspace_id;
    const left_id = zgui.dockBuilderSplitNode(state.dockspace_id, .left, 0.25, null, &main_id);

    zgui.dockBuilderDockWindow("Files", main_id);
    zgui.dockBuilderDockWindow("Tokens", main_id);
    zgui.dockBuilderDockWindow("Preprocessed", main_id);
    zgui.dockBuilderDockWindow("Parsed", main_id);
    zgui.dockBuilderDockWindow("Inspector", left_id);
    zgui.dockBuilderFinish(state.dockspace_id);
}

pub fn update() bool {
    const viewport = zgui.getMainViewport();
    _ = zgui.dockSpaceOverViewport(state.dockspace_id, viewport, .{ .passthru_central_node = true });

    renderFileTab();
    renderTokenTab();
    renderPreprocessedTab();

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

    const file = state.files.list[state.files.selected];
    _ = zgui.beginChild("file_src", .{});
    defer zgui.endChild();

    zgui.text("{s}", .{file.source});

    return true;
}

fn renderFileInspector() void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    for (state.files.list, 0..) |file, i| {
        const name = zgui.formatZ("{s}", .{file.path});
        if (zgui.button(name, .{})) {
            state.files.selected = i;
        }
    }
}

fn renderTokenTab() void {
    if (renderTokenList(state.tokens.formatted, &state.tokens.selected, "Tokens")) {
        renderTokenInspector(state.tokens.selected);
    }
}

fn renderPreprocessedTab() void {
    if (renderTokenList(state.preprocessed.formatted, &state.preprocessed.selected, "Preprocessed")) {
        renderTokenInspector(state.preprocessed.selected);
    }
}

fn renderTokenList(list: []FormattedToken, selected: *?*lib.Token, name: [:0]const u8) bool {
    const visible = zgui.begin(name, .{});
    defer zgui.end();

    if (!visible) return false;

    zgui.pushStyleColor4f(.{ .idx = .button, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    zgui.pushStyleColor4f(.{ .idx = .button_hovered, .c = .{ 1.0, 1.0, 1.0, 0.1 } });
    zgui.pushStyleColor4f(.{ .idx = .button_active, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    defer zgui.popStyleColor(.{ .count = 3 });

    zgui.pushStyleVar2f(.{ .idx = .frame_padding, .v = .{ 0, 0 } });
    defer zgui.popStyleVar(.{});

    for (list, 0..) |token, i| {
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
            selected.* = token.ptr;
        }
    }

    return true;
}

fn renderTokenInspector(selected_token: ?*lib.Token) void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    if (selected_token) |token| {
        zgui.text("{s}", .{@tagName(token.tag)});

        switch (token.tag) {
            .ident => |i| zgui.text("value = {s}", .{state.compiler_state.identifiers.get(i).?}),
            .literal => |v| zgui.text("value = {}", .{v}),
            .string => |s| zgui.text("value = \"{s}\"", .{s}),
            .directive => |directive| zgui.text("name = \"{s}\"\nargs = [{s}]", .{ state.compiler_state.identifiers.get(directive.name).?, directive.arguements }),
            else => {},
        }

        const file = state.compiler_state.files.get(token.span.source.file_id).?;
        zgui.text("originated in {s}", .{file.path});
        if (token.span.source.is_generated)
            zgui.text("result of macro expansion", .{});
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

pub const hl_keyword: u32 = zguiColor(0x7788AAFF);
pub const hl_operator: u32 = zguiColor(0x7A7A7AFF);
pub const hl_type: u32 = zguiColor(0x679f68FF);
pub const hl_string: u32 = zguiColor(0x708090FF);
pub const hl_directive: u32 = zguiColor(0x6987c5FF);
pub const hl_ident: u32 = zguiColor(0xCCCCCCFF);
pub const hl_literal: u32 = zguiColor(0xAAAAAAFF);
pub const hl_highlight: u32 = zguiColor(0xFFD866FF);

fn tokenColor(token: lib.Token) u32 {
    return switch (token.tag) {
        .@"return", .@"if", .@"else", .goto, .do, .@"while", .@"for", .@"switch", .case, .default, .@"break", .@"continue", .static, .@"extern" => hl_keyword,
        .open_paren, .close_paren, .open_brace, .close_brace, .semicolon, .tilde, .hyphen, .add, .asterisk, .slash, .percent, .ampersand, .caret, .pipe, .lshift, .rshift, .bang, .ampersand_ampersand, .pipe_pipe, .equal_equal, .bang_equal, .less_than, .less_equal, .greater_than, .greater_equal, .question_mark, .colon, .comma, .equal, .add_equal, .sub_equal, .mul_equal, .div_equal, .rem_equal, .bit_and_equal, .bit_xor_equal, .bit_or_equal, .lshift_equal, .rshift_equal, .increment, .decrement => hl_operator,
        .int, .long, .void, .float, .double, .signed, .unsigned => hl_type,
        .literal, .inf_float, .inf_double, .nan_float, .nan_double => return zguiColor(0xAAAAAAFF),
        .string => hl_string,
        .directive => hl_directive,
        .ident => hl_ident,
    };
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
