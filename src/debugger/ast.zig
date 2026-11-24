const app = @import("app.zig");
const lib = @import("cc2");
const std = @import("std");
const zgui = @import("zgui");
const ast = lib.ast;

const indent_width = 2.0;

pub fn renderParsedTab(state: *app.State) void {
    const visible = zgui.begin("Parsed", .{});
    defer zgui.end();

    if (!visible) return;

    zgui.pushStyleVar2f(.{ .idx = .frame_padding, .v = .{ 0, 0 } });
    renderProgram(&state.parsed.program, &state.parsed.selected, state);
    zgui.popStyleVar(.{});

    renderInspector(state, state.parsed.selected);
}

pub fn renderAnalysisTab(state: *app.State) void {
    const visible = zgui.begin("Analysis", .{});
    defer zgui.end();

    if (!visible) return;

    const stages = state.analysis.stages.items;
    if (stages.len == 0) {
        zgui.textDisabled("no analysis stages", .{});
        return;
    }

    state.analysis.selected_stage = @min(state.analysis.selected_stage, stages.len - 1);

    zgui.setNextItemWidth(260.0);
    const preview = zgui.formatZ("{s}", .{stages[state.analysis.selected_stage].name});
    if (zgui.beginCombo("stage", .{ .preview_value = preview })) {
        for (stages, 0..) |stage, i| {
            const name = zgui.formatZ("{s}", .{stage.name});
            if (zgui.selectable(name, .{ .selected = i == state.analysis.selected_stage })) {
                state.analysis.selected_stage = i;
                state.analysis.selected_fragment = null;
            }
        }

        zgui.endCombo();
    }

    zgui.separator();

    zgui.pushStyleVar2f(.{ .idx = .frame_padding, .v = .{ 0, 0 } });
    renderProgram(&stages[state.analysis.selected_stage].program, &state.analysis.selected_fragment, state);
    zgui.popStyleVar(.{});

    renderInspector(state, state.analysis.selected_fragment);
}

// ////////////////////////////////////////////////////////////////////////////
//                                  Rendering                                //
// ////////////////////////////////////////////////////////////////////////////

fn renderProgram(program: *ast.Program, selected: *?app.AstFragment, state: *app.State) void {
    for (program.declarations) |*declaration| {
        renderDeclaration(declaration, selected, state, true);
    }
}

fn renderDeclaration(declaration: *ast.Declaration, selected: *?app.AstFragment, state: *app.State, top_level: bool) void {
    switch (declaration.*) {
        .function => |*function| renderFunctionDeclaration(function, selected, state),
        .variable => |*variable| renderVariableDeclaration(variable, selected, state, top_level),
    }
}

fn renderFunctionDeclaration(function: *ast.FunctionDeclaration, selected: *?app.AstFragment, state: *app.State) void {
    line();
    zgui.pushIntId((app.AstFragment{ .func = function }).id());
    defer zgui.popId();

    if (coloredButton("function {s}", .{identifier(state, function.name)}, app.hl_keyword)) {
        selected.* = .{ .func = function };
    }

    coloredText(": {s}", .{@tagName(function.return_type)}, app.hl_type);
    if (function.storage_class != .none) {
        coloredText(" [{s}]", .{@tagName(function.storage_class)}, app.hl_comment);
    }

    zgui.indent(.{ .indent_w = state.space_width * indent_width });
    defer zgui.unindent(.{ .indent_w = state.space_width * indent_width });

    for (function.params) |parameter| {
        line();
        coloredText("param", .{}, app.hl_keyword);
        coloredText(" {s}", .{identifier(state, parameter.name)}, app.hl_ident);
        coloredText(": {s}", .{@tagName(parameter.ty)}, app.hl_type);
    }

    if (function.body) |body| {
        line();
        coloredText("body:", .{}, app.hl_comment);
        renderBlock(body, selected, state);
    } else {
        line();
        coloredText("body: none", .{}, app.hl_comment);
    }

    gapLine(state);
}

fn renderVariableDeclaration(variable: *ast.VariableDeclaration, selected: *?app.AstFragment, state: *app.State, top_level: bool) void {
    line();
    zgui.pushIntId((app.AstFragment{ .variable = variable }).id());
    defer zgui.popId();

    if (coloredButton("variable {s}", .{identifier(state, variable.name)}, app.hl_keyword)) {
        selected.* = .{ .variable = variable };
    }

    coloredText(": {s}", .{@tagName(variable.ty)}, app.hl_type);
    if (variable.storage_class != .none) {
        coloredText(" [{s}]", .{@tagName(variable.storage_class)}, app.hl_comment);
    }

    if (variable.init) |init| {
        childExpr(state, "init", init, selected);
    }

    if (top_level) gapLine(state);
}

fn renderBlock(block: ast.Block, selected: *?app.AstFragment, state: *app.State) void {
    zgui.indent(.{ .indent_w = state.space_width * indent_width });
    defer zgui.unindent(.{ .indent_w = state.space_width * indent_width });

    if (block.len == 0) {
        line();
        coloredText("(empty)", .{}, app.hl_comment);
        return;
    }

    for (block) |*item| {
        switch (item.*) {
            .stmt => |stmt| renderStmt(stmt, selected, state),
            .decl => |*declaration| renderDeclaration(declaration, selected, state, false),
        }
    }
}

fn renderStmt(stmt: *ast.Stmt, selected: *?app.AstFragment, state: *app.State) void {
    line();
    zgui.pushIntId((app.AstFragment{ .stmt = stmt }).id());
    defer zgui.popId();

    switch (stmt.tag) {
        .@"return" => |expr| {
            stmtLabel(stmt, "return", selected);
            childExpr(state, "value", expr, selected);
        },
        .expr => |expr| {
            stmtLabel(stmt, "expr", selected);
            childExpr(state, "value", expr, selected);
        },
        .null => stmtLabel(stmt, "null", selected),
        .goto => |name| {
            stmtLabel(stmt, "goto", selected);
            coloredText(" {s}", .{identifier(state, name)}, app.hl_ident);
        },
        .label => |label| {
            stmtLabel(stmt, "label", selected);
            coloredText(" {s}:", .{identifier(state, label.name)}, app.hl_ident);
            childStmt(state, "stmt", label.stmt, selected);
        },
        .compound => |block| {
            stmtLabel(stmt, "compound", selected);
            renderBlock(block, selected, state);
        },
        .@"break" => |name| {
            stmtLabel(stmt, "break", selected);
            if (name) |identifier_id| {
                coloredText(" {s}", .{identifier(state, identifier_id)}, app.hl_ident);
            }
        },
        .@"continue" => |name| {
            stmtLabel(stmt, "continue", selected);
            if (name) |identifier_id| {
                coloredText(" {s}", .{identifier(state, identifier_id)}, app.hl_ident);
            }
        },
        .@"while" => |while_stmt| {
            stmtLabel(stmt, "while", selected);
            coloredText(" [{s}]", .{identifier(state, while_stmt.label)}, app.hl_comment);
            childExpr(state, "cond", while_stmt.cond, selected);
            childStmt(state, "body", while_stmt.body, selected);
        },
        .do_while => |while_stmt| {
            stmtLabel(stmt, "do_while", selected);
            coloredText(" [{s}]", .{identifier(state, while_stmt.label)}, app.hl_comment);
            childStmt(state, "body", while_stmt.body, selected);
            childExpr(state, "cond", while_stmt.cond, selected);
        },
        .@"for" => |*for_stmt| {
            stmtLabel(stmt, "for", selected);
            coloredText(" [{s}]", .{identifier(state, for_stmt.label)}, app.hl_comment);
            childForInit(state, &for_stmt.init, selected);
            if (for_stmt.cond) |cond| childExpr(state, "cond", cond, selected);
            if (for_stmt.post) |post| childExpr(state, "post", post, selected);
            childStmt(state, "body", for_stmt.body, selected);
        },
        .@"if" => |if_stmt| {
            stmtLabel(stmt, "if", selected);
            childExpr(state, "cond", if_stmt.cond, selected);
            childStmt(state, "if_true", if_stmt.if_true, selected);
            if (if_stmt.if_false) |if_false| childStmt(state, "if_false", if_false, selected);
        },
        .@"switch" => |switch_stmt| {
            stmtLabel(stmt, "switch", selected);
            coloredText(" [{s}]", .{identifier(state, switch_stmt.label)}, app.hl_comment);
            childExpr(state, "value", switch_stmt.value, selected);
            childStmt(state, "body", switch_stmt.body, selected);
        },
        .case => |case| {
            stmtLabel(stmt, "case", selected);
            coloredText(" ", .{}, app.hl_operator);
            constantText(case.value);
            coloredText(" [{s}]", .{identifier(state, case.label)}, app.hl_comment);
            childStmt(state, "stmt", case.stmt, selected);
        },
        .default_case => |default_case| {
            stmtLabel(stmt, "default", selected);
            coloredText(" [{s}]", .{identifier(state, default_case.label)}, app.hl_comment);
            childStmt(state, "stmt", default_case.stmt, selected);
        },
    }
}

fn renderExpr(expr: *ast.Expr, selected: *?app.AstFragment, state: *app.State) void {
    line();
    zgui.pushIntId((app.AstFragment{ .expr = expr }).id());
    defer zgui.popId();

    switch (expr.tag) {
        .variable => |name| {
            if (coloredButton("{s}", .{identifier(state, name)}, app.hl_ident)) {
                selected.* = .{ .expr = expr };
            }
        },
        .literal => |constant| {
            if (constantButton(constant, app.hl_literal)) {
                selected.* = .{ .expr = expr };
            }
        },
        .cast => |cast| {
            exprLabel(expr, "cast to {s}", .{@tagName(cast.target_type)}, selected);
            childExpr(state, "expr", cast.expr, selected);
        },
        .unary => |unary| {
            exprLabel(expr, "unary {s}", .{unary.op.name()}, selected);
            childExpr(state, "expr", unary.expr, selected);
        },
        .binary => |binary| {
            exprLabel(expr, "binary {s}", .{binary.op.name()}, selected);
            childExpr(state, "lhs", binary.lhs, selected);
            childExpr(state, "rhs", binary.rhs, selected);
        },
        .assignment => |assignment| {
            exprLabel(expr, "assignment", .{}, selected);
            childExpr(state, "target", assignment.target, selected);
            childExpr(state, "value", assignment.value, selected);
        },
        .prefix => |prefix| {
            exprLabel(expr, "prefix {s}", .{@tagName(prefix.op)}, selected);
            childExpr(state, "target", prefix.target, selected);
        },
        .postfix => |postfix| {
            exprLabel(expr, "postfix {s}", .{@tagName(postfix.op)}, selected);
            childExpr(state, "target", postfix.target, selected);
        },
        .conditional => |conditional| {
            exprLabel(expr, "conditional", .{}, selected);
            childExpr(state, "cond", conditional.cond, selected);
            childExpr(state, "if_true", conditional.if_true, selected);
            childExpr(state, "if_false", conditional.if_false, selected);
        },
        .call => |call| {
            exprLabel(expr, "call {s}", .{identifier(state, call.name)}, selected);
            for (call.args, 0..) |arg, i| {
                childExprIndex(state, "arg", i, arg, selected);
            }
        },
    }
}

fn childExpr(state: *app.State, label: []const u8, expr: *ast.Expr, selected: *?app.AstFragment) void {
    zgui.indent(.{ .indent_w = state.space_width * indent_width });
    defer zgui.unindent(.{ .indent_w = state.space_width * indent_width });

    line();
    coloredText("{s}:", .{label}, app.hl_comment);
    renderExpr(expr, selected, state);
}

fn childExprIndex(state: *app.State, label: []const u8, index: usize, expr: *ast.Expr, selected: *?app.AstFragment) void {
    zgui.indent(.{ .indent_w = state.space_width * indent_width });
    defer zgui.unindent(.{ .indent_w = state.space_width * indent_width });

    line();
    coloredText("{s}[{d}]:", .{ label, index }, app.hl_comment);
    renderExpr(expr, selected, state);
}

fn childStmt(state: *app.State, label: []const u8, stmt: *ast.Stmt, selected: *?app.AstFragment) void {
    zgui.indent(.{ .indent_w = state.space_width * indent_width });
    defer zgui.unindent(.{ .indent_w = state.space_width * indent_width });

    line();
    coloredText("{s}:", .{label}, app.hl_comment);
    renderStmt(stmt, selected, state);
}

fn childForInit(state: *app.State, init: *ast.ForInit, selected: *?app.AstFragment) void {
    zgui.indent(.{ .indent_w = state.space_width * indent_width });
    defer zgui.unindent(.{ .indent_w = state.space_width * indent_width });

    line();
    coloredText("init:", .{}, app.hl_comment);

    switch (init.*) {
        .decl => |*d| renderVariableDeclaration(d, selected, state, false),
        .expr => |expr| renderExpr(expr, selected, state),
        .none => {
            line();
            coloredText("none", .{}, app.hl_comment);
        },
    }
}

// ////////////////////////////////////////////////////////////////////////////
//                                  Inspector                                //
// ////////////////////////////////////////////////////////////////////////////

fn renderInspector(state: *app.State, fragment: ?app.AstFragment) void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    const selected = fragment orelse {
        zgui.text("Nothing selected.", .{});
        return;
    };

    switch (selected) {
        .expr => |expr| {
            zgui.text("expr: {s}", .{@tagName(std.meta.activeTag(expr.tag))});
            zgui.text("type: {s}", .{@tagName(expr.ty)});
            renderSpan(state, expr.span);
        },
        .stmt => |stmt| {
            zgui.text("stmt: {s}", .{@tagName(std.meta.activeTag(stmt.tag))});
            renderSpan(state, stmt.span);
        },
        .variable => |variable| {
            zgui.text("variable: {s}", .{identifier(state, variable.name)});
            zgui.text("type: {s}", .{@tagName(variable.ty)});
            zgui.text("storage class: {s}", .{@tagName(variable.storage_class)});
            zgui.text("has initialiser: {}", .{variable.init != null});
            renderSpan(state, variable.span);
        },
        .func => |function| {
            zgui.text("function: {s}", .{identifier(state, function.name)});
            zgui.text("return type: {s}", .{@tagName(function.return_type)});
            zgui.text("storage class: {s}", .{@tagName(function.storage_class)});
            zgui.text("parameters: {d}", .{function.params.len});
            zgui.text("defined: {}", .{function.body != null});
            renderSpan(state, function.span);
        },
    }
}

fn renderSpan(state: *app.State, span: lib.Span) void {
    if (state.compiler_state.files.get(span.source.file_id)) |file| {
        zgui.text("span: {d}..{d} in {s}", .{ span.start, span.end, file.path });
    } else {
        zgui.text("span: {d}..{d}", .{ span.start, span.end });
    }

    if (span.source.is_generated) {
        zgui.text("generated by macro expansion", .{});
    }
}

// ////////////////////////////////////////////////////////////////////////////
//                                   Widgets                                 //
// ////////////////////////////////////////////////////////////////////////////

fn stmtLabel(stmt: *ast.Stmt, name: []const u8, selected: *?app.AstFragment) void {
    if (coloredButton("{s}", .{name}, app.hl_keyword)) {
        selected.* = .{ .stmt = stmt };
    }
}

fn exprLabel(expr: *ast.Expr, comptime fmt: []const u8, args: anytype, selected: *?app.AstFragment) void {
    if (coloredButton(fmt, args, app.hl_instruction)) {
        selected.* = .{ .expr = expr };
    }
}

fn coloredText(comptime fmt: []const u8, args: anytype, color: u32) void {
    zgui.pushStyleColor1u(.{ .idx = .text, .c = color });
    defer zgui.popStyleColor(.{});
    zgui.sameLine(.{});
    zgui.text(fmt, args);
}

fn coloredButton(comptime fmt: []const u8, args: anytype, color: u32) bool {
    zgui.pushStyleColor4f(.{ .idx = .button, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    zgui.pushStyleColor4f(.{ .idx = .button_hovered, .c = .{ 1.0, 1.0, 1.0, 0.1 } });
    zgui.pushStyleColor4f(.{ .idx = .button_active, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    zgui.pushStyleColor1u(.{ .idx = .text, .c = color });
    defer zgui.popStyleColor(.{ .count = 4 });
    zgui.sameLine(.{});
    return zgui.button(zgui.formatZ(fmt, args), .{});
}

fn constantButton(constant: lib.Constant, color: u32) bool {
    return switch (constant) {
        .int => |n| coloredButton("{d}", .{n}, color),
        .uint => |n| coloredButton("{d}", .{n}, color),
        .long => |n| coloredButton("{d}", .{n}, color),
        .ulong => |n| coloredButton("{d}", .{n}, color),
        .float => |n| coloredButton("{d}", .{n}, color),
        .double => |n| coloredButton("{d}", .{n}, color),
    };
}

fn constantText(constant: lib.Constant) void {
    switch (constant) {
        .int => |n| coloredText("{d}", .{n}, app.hl_literal),
        .uint => |n| coloredText("{d}", .{n}, app.hl_literal),
        .long => |n| coloredText("{d}", .{n}, app.hl_literal),
        .ulong => |n| coloredText("{d}", .{n}, app.hl_literal),
        .float => |n| coloredText("{d}", .{n}, app.hl_literal),
        .double => |n| coloredText("{d}", .{n}, app.hl_literal),
    }
}

fn identifier(state: *app.State, id: lib.Identifier) []const u8 {
    return state.compiler_state.identifiers.get(id) orelse "<unknown>";
}

fn line() void {
    zgui.dummy(.{ .w = 0.0, .h = 0.0 });
}

fn gapLine(state: *app.State) void {
    zgui.dummy(.{ .w = 0.0, .h = state.line_height * 2.0 });
}
