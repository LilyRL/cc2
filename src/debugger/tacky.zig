const app = @import("app.zig");
const std = @import("std");
const lib = @import("cc2");
const zgui = @import("zgui");
const tacky = lib.tacky;

pub fn renderTackyTab(state: *app.State) void {
    const visible = zgui.begin("Tacky", .{});
    defer zgui.end();

    if (!visible) return;

    renderTacky(state);
}

fn renderTacky(state: *app.State) void {
    for (state.tacky.program.declarations.items) |top_level| {
        switch (top_level) {
            .function => |f| renderFunction(f, state),
            .variable => |v| renderVariable(v, state),
        }
    }
}

fn renderFunction(function: tacky.Function, state: *app.State) void {
    const symbol = state.symbols.get(function.name).?;
    const return_type = symbol.ty;

    typeLabel(return_type);
    symbolButton(function.name, state);
    opLabel("(");

    if (function.params.len == 0) {
        coloredText("void", .{}, app.hl_type);
    } else {
        for (function.params, 0..) |param, i| {
            if (i != 0) {
                opLabel(", ");
            }

            typeLabel(param.ty);
            symbolButton(param.name, state);
        }
    }

    opLabel("):");

    newline();
    zgui.indent(.{ .indent_w = state.space_width * 4.0 });
    for (function.body.items) |instruction| {
        renderInstruction(instruction, state);
        newline();
    }
    zgui.unindent(.{ .indent_w = state.space_width * 4.0 });
    gapLine(state);
}

fn renderInstruction(instruction: tacky.Instruction, state: *app.State) void {
    switch (instruction) {
        .binary => |b| {
            renderValue(b.dst, state);
            opLabel("=");
            instructionLabel(@tagName(b.op));
            renderValue(b.lhs, state);
            renderValue(b.rhs, state);
        },
        .unary => |u| {
            renderValue(u.dst, state);
            opLabel("=");
            instructionLabel(@tagName(u.op));
            renderValue(u.src, state);
        },
        .convert => |c| {
            renderValue(c.dst, state);
            opLabel("=");
            instructionLabel("convert");
            renderValue(c.src, state);
        },
        .call => |c| {
            renderValue(c.dst, state);
            opLabel("=");
            instructionLabel("call");
            symbolButton(c.name, state);
            opLabel("(");

            for (c.args, 0..) |arg, i| {
                if (i != 0) {
                    opLabel(", ");
                }

                renderValue(arg, state);
            }

            opLabel(")");
        },
        .copy => |c| {
            renderValue(c.dst, state);
            opLabel("=");
            renderValue(c.src, state);
        },
        .jmp => |to| {
            instructionLabel("jmp");
            symbolButton(to, state);
        },
        .jnz => |j| {
            instructionLabel("jnz");
            renderValue(j.cond, state);
            opLabel("->");
            symbolButton(j.target, state);
        },
        .jz => |j| {
            instructionLabel("jz");
            renderValue(j.cond, state);
            opLabel("->");
            symbolButton(j.target, state);
        },
        .label => |name| {
            zgui.unindent(.{ .indent_w = state.space_width * 2.0 });
            defer zgui.indent(.{ .indent_w = state.space_width * 2.0 });
            symbolButton(name, state);
            opLabel(":");
        },
        .ret => |value| {
            instructionLabel("ret");
            renderValue(value, state);
        },
        .sign_extend => |op| renderSrcDst("sign extend", op, state),
        .zero_extend => |op| renderSrcDst("zero extend", op, state),
        .truncate => |op| renderSrcDst("truncate", op, state),
        .comment => |u| coloredText(";; {s}", .{u}, app.hl_comment),
    }

    newline();
}

fn renderValue(value: lib.tacky.Value, state: *app.State) void {
    switch (value) {
        .variable => |name| symbolButton(name, state),
        .constant => |constant| constantButton(constant, state),
    }
}

fn renderVariable(variable: tacky.StaticVariable, state: *app.State) void {
    _ = variable;
    _ = state;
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

fn renderSrcDst(instruction_name: []const u8, src_dst: lib.tacky.Instruction.SrcDst, state: *app.State) void {
    renderValue(src_dst.dst, state);
    opLabel("=");
    instructionLabel(instruction_name);
    renderValue(src_dst.src, state);
}

fn symbolButton(name: lib.Identifier, state: *app.State) void {
    if (coloredButton("{s}", .{state.compiler_state.identifiers.get(name).?}, app.hl_ident)) {
        state.tacky.selected = .{ .symbol = name };
    }
}

fn constantButton(value: lib.Constant, state: *app.State) void {
    const clicked = switch (value) {
        .int => |n| coloredButton("{d}", .{n}, app.hl_literal),
        .uint => |n| coloredButton("{d}", .{n}, app.hl_literal),
        .long => |n| coloredButton("{d}", .{n}, app.hl_literal),
        .ulong => |n| coloredButton("{d}", .{n}, app.hl_literal),
        .float => |n| coloredButton("{d}", .{n}, app.hl_literal),
        .double => |n| coloredButton("{d}", .{n}, app.hl_literal),
    };

    if (clicked) {
        state.tacky.selected = .{ .constant = value };
    }
}

fn typeLabel(ty: lib.Type) void {
    coloredText("{s}", .{@tagName(ty)}, app.hl_type);
}

fn opLabel(symbol: []const u8) void {
    coloredText("{s}", .{symbol}, app.hl_operator);
}

fn instructionLabel(name: []const u8) void {
    coloredText("{s}", .{name}, app.hl_instruction);
}

fn newline() void {
    zgui.dummy(.{ .w = 0.0, .h = 0.0 });
}

fn gapLine(state: *app.State) void {
    zgui.dummy(.{ .h = state.line_height, .w = 0.0 });
}
