const std = @import("std");
const rl = @import("raylib");
const ui = @import("lzgui");
const raylib_backend = @import("raylib_backend");
const lib = @import("cc2");
const compiler = @import("compiler.zig");
const utils = @import("utils.zig");

const font_path = "debugger2/resources/inter.ttf";

const App = struct {
    compiler_state: compiler.State,
    cache_arena: std.heap.ArenaAllocator,
    source_cache: ?[]?*CachedStage = null,
    selected_stages: [2]usize = .{ 0, 1 },
    selected_window: usize = 0,
    hovered_span: ?lib.Span = null,
    currently_inspected: ?[]const utils.TokenData = null,

    fn deinit(self: *App) void {
        self.cache_arena.deinit();
    }

    fn getCachedStage(self: *App, stage_index: usize, syntax: []const utils.Element) *CachedStage {
        const allocator = self.cache_arena.allocator();
        if (self.source_cache == null) {
            const cache = allocator.alloc(?*CachedStage, self.compiler_state.stages.items.len) catch @panic("out of memory");
            @memset(cache, null);
            self.source_cache = cache;
        }
        const cache = self.source_cache.?;
        if (cache[stage_index]) |cached| return cached;

        const cached = allocator.create(CachedStage) catch @panic("out of memory");
        cached.* = CachedStage.init(allocator, self, syntax);
        cache[stage_index] = cached;
        return cached;
    }
};

const SelectStageHolder = struct {
    app: *App,
    window: usize,
    stage: usize,

    fn run(raw: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.app.selected_stages[self.window] = self.stage;
        self.app.selected_window = self.window;
    }
};

const SelectWindowHolder = struct {
    app: *App,
    window: usize,

    fn run(raw: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.app.selected_window = self.window;
    }
};

const InspectHolder = struct {
    app: *App,
    data: []const utils.TokenData,

    fn run(raw: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.app.currently_inspected = self.data;
    }
};

const HoverHolder = struct {
    app: *App,
    span: lib.Span,

    fn run(raw: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.app.hovered_span = self.span;
    }
};

fn allocHolderWith(allocator: std.mem.Allocator, comptime T: type, value: T) *T {
    const holder = allocator.create(T) catch @panic("out of memory");
    holder.* = value;
    return holder;
}

fn allocHolder(ctx: *ui.Ctx, comptime T: type, value: T) *T {
    return allocHolderWith(ctx.arena.allocator(), T, value);
}

fn selectStageAction(ctx: *ui.Ctx, app: *App, window: usize, stage: usize) ui.Action {
    const holder = allocHolder(ctx, SelectStageHolder, .{ .app = app, .window = window, .stage = stage });
    return .{ .run_with_state = .{ .state = @ptrCast(holder), .func = SelectStageHolder.run } };
}

fn selectWindowAction(ctx: *ui.Ctx, app: *App, window: usize) ui.Action {
    const holder = allocHolder(ctx, SelectWindowHolder, .{ .app = app, .window = window });
    return .{ .run_with_state = .{ .state = @ptrCast(holder), .func = SelectWindowHolder.run } };
}

fn inspectAction(allocator: std.mem.Allocator, app: *App, data: []const utils.TokenData) ui.Action {
    const holder = allocHolderWith(allocator, InspectHolder, .{ .app = app, .data = data });
    return .{ .run_with_state = .{ .state = @ptrCast(holder), .func = InspectHolder.run } };
}

fn hoverAction(allocator: std.mem.Allocator, app: *App, span: lib.Span) ui.Action {
    const holder = allocHolderWith(allocator, HoverHolder, .{ .app = app, .span = span });
    return .{ .run_with_state = .{ .state = @ptrCast(holder), .func = HoverHolder.run } };
}

fn sameSource(a: lib.CodeSource, b: lib.CodeSource) bool {
    if (a.is_generated != b.is_generated) return false;
    if (a.is_generated) return true;
    return a.file_id.raw == b.file_id.raw;
}

fn tokenInside(span: ?lib.Span, highlighted: lib.Span) bool {
    const s = span orelse return false;
    if (!sameSource(s.source, highlighted.source)) return false;
    return s.start >= highlighted.start and s.start <= highlighted.end and
        s.end >= highlighted.start and s.end <= highlighted.end;
}

fn tokenHighlighted(source_span: ?lib.Span, hovered: ?lib.Span) bool {
    const highlighted = hovered orelse return false;
    return tokenInside(source_span, highlighted);
}

fn elementHighlighted(element: utils.Element, hovered: ?lib.Span) bool {
    return switch (element) {
        .token => |token| tokenHighlighted(token.span, hovered),
        else => false,
    };
}

fn tokenColor(hex: []const u8) ui.Color {
    if (std.mem.eql(u8, hex, utils.hl_keyword) or std.mem.eql(u8, hex, utils.hl_instruction)) return .blue_700;
    if (std.mem.eql(u8, hex, utils.hl_operator)) return .neutral_500;
    if (std.mem.eql(u8, hex, utils.hl_type)) return .green_700;
    if (std.mem.eql(u8, hex, utils.hl_string)) return .slate_500;
    if (std.mem.eql(u8, hex, utils.hl_directive)) return .indigo_500;
    if (std.mem.eql(u8, hex, utils.hl_ident)) return .neutral_900;
    if (std.mem.eql(u8, hex, utils.hl_literal)) return .neutral_600;
    if (std.mem.eql(u8, hex, utils.hl_highlight)) return .amber_600;
    if (std.mem.eql(u8, hex, utils.hl_comment)) return .neutral_400;

    if (hex.len == 7 and hex[0] == '#') {
        if (std.fmt.parseInt(u24, hex[1..], 16)) |value| {
            return ui.Color.hex(@intCast(value));
        } else |_| {}
    }
    return .neutral_900;
}

const Line = struct {
    items: []const usize,
};

fn splitLines(arena: std.mem.Allocator, syntax: []const utils.Element) []const Line {
    var lines = std.ArrayList(Line).empty;
    var current = std.ArrayList(usize).empty;

    for (syntax, 0..) |element, index| {
        switch (element) {
            .newlines => |count| {
                var remaining = count;
                while (remaining > 0) : (remaining -= 1) {
                    const owned = current.toOwnedSlice(arena) catch @panic("out of memory");
                    lines.append(arena, .{ .items = owned }) catch @panic("out of memory");
                }
            },
            else => current.append(arena, index) catch @panic("out of memory"),
        }
    }

    if (current.items.len > 0 or lines.items.len == 0) {
        const owned = current.toOwnedSlice(arena) catch @panic("out of memory");
        lines.append(arena, .{ .items = owned }) catch @panic("out of memory");
    }

    return lines.toOwnedSlice(arena) catch @panic("out of memory");
}

const spaces_pool: [64]u8 = @splat(' ');

fn spacesSlice(arena: std.mem.Allocator, count: usize) []const u8 {
    if (count <= spaces_pool.len) return spaces_pool[0..count];
    const spaces = arena.alloc(u8, count) catch @panic("out of memory");
    @memset(spaces, ' ');
    return spaces;
}

const no_span: u32 = std.math.maxInt(u32);

const CachedStage = struct {
    lines: []const Line,
    spans: []ui.RichText.Span,
    item_span: []u32,
    number_spans: []ui.RichText.Span,

    fn init(allocator: std.mem.Allocator, app: *App, syntax: []const utils.Element) CachedStage {
        const lines = splitLines(allocator, syntax);

        var numbers = std.ArrayList(u8).empty;
        numbers.ensureTotalCapacity(allocator, lines.len * 4) catch @panic("out of memory");
        var spans = std.ArrayList(ui.RichText.Span).empty;
        spans.ensureTotalCapacity(allocator, syntax.len + lines.len) catch @panic("out of memory");

        const item_span = allocator.alloc(u32, syntax.len) catch @panic("out of memory");
        @memset(item_span, no_span);

        for (lines, 0..) |line, line_index| {
            if (line_index != 0) {
                numbers.append(allocator, '\n') catch @panic("out of memory");
                spans.append(allocator, .{ .text = "\n", .color = .neutral_900 }) catch @panic("out of memory");
            }
            numbers.print(allocator, "{d}", .{line_index}) catch @panic("out of memory");

            const line_span_start = spans.items.len;
            for (line.items) |syntax_index| {
                switch (syntax[syntax_index]) {
                    .token => |token| {
                        if (token.text.len == 0) continue;
                        var span = ui.RichText.Span{
                            .text = token.text,
                            .color = tokenColor(token.color),
                        };
                        if (token.data) |data| {
                            span.click_action = inspectAction(allocator, app, data);
                            if (token.span) |source_span| {
                                span.hover_action = hoverAction(allocator, app, source_span);
                            }
                        }
                        item_span[syntax_index] = @intCast(spans.items.len);
                        spans.append(allocator, span) catch @panic("out of memory");
                    },
                    .space => |count| {
                        if (count == 0) continue;
                        item_span[syntax_index] = @intCast(spans.items.len);
                        spans.append(allocator, .{
                            .text = spacesSlice(allocator, count),
                            .color = .neutral_900,
                        }) catch @panic("out of memory");
                    },
                    .newlines => {},
                }
            }
            if (spans.items.len == line_span_start) {
                spans.append(allocator, .{ .text = " ", .color = .neutral_900 }) catch @panic("out of memory");
            }
        }

        const owned_spans = spans.toOwnedSlice(allocator) catch @panic("out of memory");
        const numbers_text = numbers.toOwnedSlice(allocator) catch @panic("out of memory");
        const number_spans = allocator.alloc(ui.RichText.Span, 1) catch @panic("out of memory");
        number_spans[0] = .{ .text = numbers_text, .color = .neutral_500 };

        return .{
            .lines = lines,
            .spans = owned_spans,
            .item_span = item_span,
            .number_spans = number_spans,
        };
    }

    fn updateHighlights(self: *CachedStage, app: *App, syntax: []const utils.Element) void {
        for (self.lines) |line| {
            const items = line.items;
            for (items, 0..) |syntax_index, i| {
                const span_index = self.item_span[syntax_index];
                if (span_index == no_span) continue;
                const highlighted = switch (syntax[syntax_index]) {
                    .token => |token| tokenHighlighted(token.span, app.hovered_span),
                    .space => blk: {
                        if (i == 0 or i + 1 >= items.len) break :blk false;
                        break :blk elementHighlighted(syntax[items[i - 1]], app.hovered_span) and
                            elementHighlighted(syntax[items[i + 1]], app.hovered_span);
                    },
                    .newlines => false,
                };
                self.spans[span_index].background = if (highlighted) .amber_200 else null;
            }
        }
    }
};

fn buildSourceLines(ctx: *ui.Ctx, app: *App, stage_index: usize, syntax: []const utils.Element) *ui.Element {
    const cached = app.getCachedStage(stage_index, syntax);
    cached.updateHighlights(app, syntax);

    const numbers_node = ctx.box(.{
        .fill = .neutral_200,
        .size = .fit,
    }, ctx.padding(.xy(10, 8), ctx.richText(.{ .wrap = .none }, cached.number_spans)));

    const source = ctx.padding(.all(8), ctx.richText(.{ .wrap = .none }, cached.spans));

    return ctx.row(.{ .gap = 0 }, &.{ numbers_node, source });
}

fn buildInspector(ctx: *ui.Ctx, app: *App) *ui.Element {
    const arena = ctx.arena.allocator();
    var rows = std.ArrayList(*ui.Element).empty;

    if (app.currently_inspected) |data| {
        for (data) |entry| {
            const key_width: f32 = 100.0;
            const key = ctx.box(.{
                .size = .{ .x = .{ .fixed = key_width }, .y = .fit },
            }, ctx.text(.{
                .wrap = .none,
                .color = .neutral_600,
            }, entry.key));

            const value = ctx.box(.{
                .size = .{ .x = .grow, .y = .fit },
            }, ctx.text(.{
                .wrap = .none,
                .color = .neutral_900,
            }, entry.value));

            rows.append(arena, ctx.row(.{ .gap = 10 }, &.{ key, value })) catch @panic("out of memory");
        }
    }

    const content = ctx.col(.{ .gap = 4 }, rows.items);
    return ctx.card(.{
        .scroll = ui.sid(@src()),
        .padding = 10,
        .level = 1,
    }, content);
}

fn buildStageList(ctx: *ui.Ctx, app: *App) *ui.Element {
    const arena = ctx.arena.allocator();
    const stage_nodes = arena.alloc(*ui.Element, app.compiler_state.stages.items.len) catch @panic("out of memory");

    for (app.compiler_state.stages.items, 0..) |stage, index| {
        const selected = app.selected_stages[app.selected_window] == index;
        const label: []const u8 = switch (stage) {
            .success => |success| success.name,
            .failiure => "Error",
        };
        const label_color: ui.Color = switch (stage) {
            .success => .neutral_900,
            .failiure => .red_700,
        };

        const body = ctx.box(.{
            .fill = if (selected) .neutral_300 else null,
            .hover_fill = .neutral_200,
            .size = .{ .x = .grow, .y = .fit },
        }, ctx.padding(.xy(8, 4), ctx.text(.{
            .wrap = .none,
            .color = label_color,
        }, label)));

        stage_nodes[index] = ctx.button(.{
            .on_click = selectStageAction(ctx, app, app.selected_window, index),
        }, body);
    }

    return ctx.card(.{
        .scroll = ui.sid(@src()),
        .padding = 6,
        .level = 1,
    }, ctx.col(.{ .gap = 2 }, stage_nodes));
}

fn buildFailurePane(ctx: *ui.Ctx, message: []const u8, border_color: ui.Color, action: ui.Action) *ui.Element {
    const content = ctx.padding(.all(10), ctx.text(.{
        .wrap = .none,
        .color = .red_700,
    }, message));

    const pane = ctx.box(.{
        .fill = .neutral_50,
        .border = .new(border_color, 2),
        .size = .grow,
    }, content);

    return ctx.button(.{ .on_click = action }, pane);
}

fn buildSourcePane(ctx: *ui.Ctx, app: *App, window: usize) *ui.Element {
    const border_color: ui.Color = if (app.selected_window == window) .blue_500 else .neutral_200;
    const action = selectWindowAction(ctx, app, window);
    const stage_index = @min(app.selected_stages[window], app.compiler_state.stages.items.len - 1);
    const stage = app.compiler_state.stages.items[stage_index];

    switch (stage) {
        .failiure => |message| return buildFailurePane(ctx, message, border_color, action),
        .success => |success| {
            const scroll_id = ui.sid(@src()) + window;
            const content = buildSourceLines(ctx, app, stage_index, success.syntax);
            const scroll = ctx.scroll(.{}, scroll_id, content);
            const pane = ctx.box(.{
                .fill = .neutral_50,
                .border = .new(border_color, 2),
                .size = .grow,
            }, scroll);
            return ctx.button(.{ .on_click = action }, pane);
        },
    }
}

fn buildUi(ctx: *ui.Ctx, app: *App) *ui.Element {
    const window = ctx.windowRect();

    const stage_count = app.compiler_state.stages.items.len;
    const stage_height = @min(
        @as(f32, @floatFromInt(stage_count)) * 28.0 + 24.0,
        @max(80.0, window.height * 0.4),
    );

    const inspector = buildInspector(ctx, app);
    const stages = buildStageList(ctx, app);
    const sidebar = ctx.dock(ui.sid(@src()), .{
        .orientation = .horizontal,
        .default_split = .{ .fixed_size_b = stage_height },
        .divider = .new(.neutral_200, 2),
    }, inspector, stages);

    const left_pane = buildSourcePane(ctx, app, 0);
    const right_pane = buildSourcePane(ctx, app, 1);
    const panes = ctx.dock(ui.sid(@src()), .{
        .orientation = .vertical,
        .default_split = .{ .proportion = 0.5 },
        .divider = .new(.neutral_200, 2),
    }, left_pane, right_pane);

    const body = ctx.dock(ui.sid(@src()), .{
        .orientation = .vertical,
        .default_split = .{ .fixed_size_a = 290.0 },
        .divider = .new(.neutral_200, 2),
    }, sidebar, panes);

    return ctx.padding(.all(5), body);
}

pub fn main(init: std.process.Init) !void {
    rl.setConfigFlags(.{ .window_resizable = true });
    rl.initWindow(1400, 900, "cc2 debugger");
    defer rl.closeWindow();

    var backend_state = raylib_backend.State{ .gpa = init.gpa, .fonts = .init(init.gpa) };
    const backend = ui.Backend{
        .state = @ptrCast(&backend_state),
        .vtable = &raylib_backend.vtable,
    };

    var ui_arena = std.heap.ArenaAllocator.init(init.gpa);
    defer ui_arena.deinit();

    var ctx = try ui.Ctx.new(init.gpa, &ui_arena, backend, font_path);
    defer ctx.deinit();

    rl.setTargetFPS(60);

    var app = App{
        .compiler_state = compiler.State.new(init),
        .cache_arena = std.heap.ArenaAllocator.init(init.gpa),
    };
    defer app.deinit();
    defer app.compiler_state.deinit();

    const stage_len = app.compiler_state.stages.items.len;
    if (stage_len > 0) {
        app.selected_stages[0] = 0;
        app.selected_stages[1] = @min(1, stage_len - 1);
    }

    while (!rl.windowShouldClose()) {
        rl.beginDrawing();
        defer rl.endDrawing();

        ctx.update();
        const root = buildUi(&ctx, &app);
        app.hovered_span = null;

        rl.clearBackground(rl.Color.white);
        _ = root.drawAndFree(ctx.windowRect());
    }
}
