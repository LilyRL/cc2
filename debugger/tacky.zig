const app = @import("app.zig");
const std = @import("std");
const lib = @import("cc2");
const zgui = @import("zgui");
const tacky = lib.tacky;

pub fn renderTackyTab(state: *app.State) void {
    const visible = zgui.begin("Tacky", .{});
    defer zgui.end();

    if (!visible) return;

    zgui.pushStyleVar2f(.{ .idx = .frame_padding, .v = .{ 0, 0 } });
    renderTacky(state);
    zgui.popStyleVar(.{});

    renderTackyInspector(state);
}

fn renderTackyInspector(state: *app.State) void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    const fragment = state.tacky.selected;

    if (fragment) |f| {
        switch (f) {
            .symbol => |s| {
                const name = state.compiler_state.identifiers.get(s).?;
                if (state.compiler_state.symbols.get(s)) |symbol| {
                    const ty = @tagName(symbol.ty);

                    switch (symbol.attributes) {
                        .function => |func| zgui.text("function {s}\ndefined: {}\nglobal: {}\nreturn type: {s}", .{ name, func.defined, func.global, ty }),
                        .local => zgui.text("local {s}\ntype: {s}", .{ name, ty }),
                        .static => |static_variable| {
                            zgui.text("static variable {s}\nglobal: {}\ntype: {s}", .{ name, static_variable.global, ty });
                            switch (static_variable.init) {
                                .constant => |static_init| switch (static_init) {
                                    .int => |n| zgui.text("init: int({d})", .{n}),
                                    .uint => |n| zgui.text("init: uint({d})", .{n}),
                                    .long => |n| zgui.text("init: long({d})", .{n}),
                                    .ulong => |n| zgui.text("init: ulong({d})", .{n}),
                                    .float => |n| zgui.text("init: float({d})", .{n}),
                                    .double => |n| zgui.text("init: double({d})", .{n}),
                                },
                                .none => zgui.text("init: none", .{}),
                                .tentitive => zgui.text("init: tentitively 0", .{}),
                                .pending => zgui.text("init: pending evaluation", .{}),
                            }
                        },
                    }

                    if (state.compiler_state.files.get(symbol.declared_at.source.file_id)) |file| {
                        zgui.text("declared at: {d}..{d} in {s}", .{ symbol.declared_at.start, symbol.declared_at.end, file.path });
                    }
                    if (symbol.declared_at.source.is_generated) {
                        zgui.text("generated", .{});
                    }
                } else {
                    zgui.text("label {s}", .{name});
                }
            },
            .constant => |c| {
                switch (c) {
                    .int => |n| zgui.text("constant: int({d})", .{n}),
                    .uint => |n| zgui.text("constant: uint({d})", .{n}),
                    .long => |n| zgui.text("constant: long({d})", .{n}),
                    .ulong => |n| zgui.text("constant: ulong({d})", .{n}),
                    .float => |n| zgui.text("constant: float({d})", .{n}),
                    .double => |n| zgui.text("constant: double({d})", .{n}),
                }

                renderConstantDetails(c);
            },
        }
    } else {
        zgui.text("Nothing selected.", .{});
    }
}

fn renderConstantDetails(constant: lib.Constant) void {
    switch (constant) {
        .int => |value| {
            const bits: u32 = @bitCast(value);
            zgui.text("binary: 0b{b:0>32}\noctal: 0o{o:0>11}\nhex: 0x{x:0>8}", .{ bits, bits, bits });
        },
        .uint => |value| {
            zgui.text("binary: 0b{b:0>32}\noctal: 0o{o:0>11}\nhex: 0x{x:0>8}", .{ value, value, value });
        },
        .long => |value| {
            const bits: u64 = @bitCast(value);
            zgui.text("binary: 0b{b:0>64}\noctal: 0o{o:0>22}\nhex: 0x{x:0>16}", .{ bits, bits, bits });
        },
        .ulong => |value| {
            zgui.text("binary: 0b{b:0>64}\noctal: 0o{o:0>22}\nhex: 0x{x:0>16}", .{ value, value, value });
        },
        .float => |value| {
            const bits: u32 = @bitCast(value);
            zgui.text("binary: 0b{b:0>32}", .{bits});
        },
        .double => |value| {
            const bits: u64 = @bitCast(value);
            zgui.text("binary: 0b{b:0>64}", .{bits});
        },
    }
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
    const symbol = state.compiler_state.symbols.get(function.name).?;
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

    zgui.indent(.{ .indent_w = state.space_width * 4.0 });
    newline();
    for (function.body.items, 0..) |instruction, i| {
        const id = i + function.name.id * 1000;
        zgui.pushIntId(@intCast(id));
        defer zgui.popId();
        renderInstruction(instruction, state);
        newline();
    }
    zgui.unindent(.{ .indent_w = state.space_width * 4.0 });
    gapLine(state);
    newline();
}

fn renderInstruction(instruction: tacky.Instruction, state: *app.State) void {
    switch (instruction.tag) {
        .binary => |b| {
            renderValue(b.dst, state, 1);
            opLabel("=");
            instructionLabel(@tagName(b.op));
            renderValue(b.lhs, state, 2);
            renderValue(b.rhs, state, 3);
        },
        .unary => |u| {
            renderValue(u.dst, state, 1);
            opLabel("=");
            instructionLabel(@tagName(u.op));
            renderValue(u.src, state, 2);
        },
        .convert => |c| {
            renderValue(c.dst, state, 1);
            opLabel("=");
            instructionLabel("convert");
            renderValue(c.src, state, 2);
        },
        .call => |c| {
            renderValue(c.dst, state, 1);
            opLabel("=");
            instructionLabel("call");
            symbolButton(c.name, state);
            opLabel("(");

            for (c.args, 0..) |arg, i| {
                if (i != 0) {
                    opLabel(", ");
                }

                renderValue(arg, state, @intCast(i));
            }

            opLabel(")");
        },
        .copy => |c| {
            renderValue(c.dst, state, 1);
            opLabel("=");
            renderValue(c.src, state, 2);
        },
        .jmp => |to| {
            instructionLabel("jmp");
            symbolButton(to, state);
        },
        .jnz => |j| {
            instructionLabel("jnz");
            renderValue(j.cond, state, 1);
            opLabel("->");
            symbolButton(j.target, state);
        },
        .jz => |j| {
            instructionLabel("jz");
            renderValue(j.cond, state, 1);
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
            renderValue(value, state, 1);
        },
        .sign_extend => |op| renderSrcDst("sign extend", op, state),
        .zero_extend => |op| renderSrcDst("zero extend", op, state),
        .truncate => |op| renderSrcDst("truncate", op, state),
        .comment => |u| coloredText(";; {s}", .{u}, app.hl_comment),
    }

    newline();
}

fn renderValue(value: lib.tacky.Value, state: *app.State, id: i32) void {
    zgui.pushIntId(id);
    defer zgui.popId();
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
    renderValue(src_dst.dst, state, 1);
    opLabel("=");
    instructionLabel(instruction_name);
    renderValue(src_dst.src, state, 2);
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
    zgui.dummy(.{ .h = state.line_height * 2.0, .w = 0.0 });
}
