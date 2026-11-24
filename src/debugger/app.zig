const std = @import("std");
const lib = @import("cc2");
const zgui = @import("zgui");

const harness = @import("harness.zig");
const tokens = @import("tokens.zig");
const tacky = @import("tacky.zig");
const ast_view = @import("ast.zig");

pub const hl_keyword: u32 = zguiColor(0x7788AAFF);
pub const hl_operator: u32 = zguiColor(0x7A7A7AFF);
pub const hl_type: u32 = zguiColor(0x679f68FF);
pub const hl_string: u32 = zguiColor(0x708090FF);
pub const hl_directive: u32 = zguiColor(0x6987c5FF);
pub const hl_ident: u32 = zguiColor(0xCCCCCCFF);
pub const hl_literal: u32 = zguiColor(0xAAAAAAFF);
pub const hl_highlight: u32 = zguiColor(0xFFD866FF);
pub const hl_instruction: u32 = zguiColor(0x7788AAFF);
pub const hl_comment: u32 = zguiColor(0x3A3A3AFF);

pub const SourceRange = struct {
    start: usize,
    end: usize,
    span: lib.Span,
};

pub const State = struct {
    dockspace_id: u32,
    compiler_state: lib.State,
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
        formatted: []tokens.FormattedToken,
    },
    preprocessed: struct {
        selected: ?*lib.Token,
        tokens: std.ArrayList(lib.Token),
        formatted: []tokens.FormattedToken,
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
    tacky: struct {
        program: lib.tacky.Program,
        selected: ?TackyFragment,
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

pub const TackyFragment = union(enum) {
    symbol: lib.Identifier,
    constant: lib.Constant,
};

pub var state: State = .{
    .dockspace_id = 129873,
    // SAFETY: these are all overwritten in compile()
    .compiler_state = undefined,
    .gpa = undefined,
    .arena = undefined,

    .line_height = 0.0,
    .space_width = 0.0,

    .files = .{ .selected = 0, .list = undefined },
    .tokens = .{ .selected = null, .formatted = undefined, .list = undefined },
    .preprocessed = .{ .selected = null, .formatted = undefined, .tokens = undefined },
    .parsed = .{ .selected = null, .program = undefined },
    .analysis = .{ .selected_stage = 0, .selected_fragment = null, .stages = undefined },
    .tacky = .{ .program = undefined, .selected = null },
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

    state.tokens.formatted = tokens.formatTokenList(state.tokens.list.items);
    state.preprocessed.formatted = tokens.formatTokenList(state.preprocessed.tokens.items);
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
    zgui.dockBuilderDockWindow("Analysis", main_id);
    zgui.dockBuilderDockWindow("Final Ast", main_id);
    zgui.dockBuilderDockWindow("Tacky", main_id);
    zgui.dockBuilderDockWindow("Asm transformations", main_id);
    zgui.dockBuilderDockWindow("Final Asm", main_id);
    zgui.dockBuilderDockWindow("Inspector", left_id);
    zgui.dockBuilderFinish(state.dockspace_id);
}

pub fn update() bool {
    const viewport = zgui.getMainViewport();
    _ = zgui.dockSpaceOverViewport(state.dockspace_id, viewport, .{ .passthru_central_node = true });

    renderFileTab();
    tokens.renderTokenTab();
    tokens.renderPreprocessedTab();
    ast_view.renderParsedTab(&state);
    ast_view.renderAnalysisTab(&state);
    tacky.renderTackyTab(&state);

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

fn zguiColor(c: u32) u32 {
    const r = (c >> 24) & 0xFF;
    const g = (c >> 16) & 0xFF;
    const b = (c >> 8) & 0xFF;
    const a = c & 0xFF;

    return (@as(u32, a) << 24) | (@as(u32, b) << 16) | (@as(u32, g) << 8) | r;
}

pub fn deinit() void {
    state.deinit();
}
