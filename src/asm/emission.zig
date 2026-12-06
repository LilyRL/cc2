const lib = @import("../root.zig");
const std = @import("std");

const assembly = lib.assembly;
const Writer = std.Io.Writer;
const Error = lib.WriterError;
const State = lib.State;

pub fn writeProgram(program: *const assembly.Program, writer: *Writer, state: *State) Error!void {
    if (state.target.binary_format == .elf)
        try writer.writeAll("    .section .note.GNU-stack,\"\",@progbits\n\n");

    var const_iter = program.constants.valueIterator();
    while (const_iter.next()) |constant| {
        try writeConstant(constant, writer, state);
        try writer.writeAll("\n");
    }

    for (program.variables.items) |*variable| {
        try writeVariable(variable, writer, state);
        try writer.writeAll("\n");
    }

    for (program.functions.items) |*func| {
        try writeFunction(func, writer, state);
        try writer.writeAll("\n");
    }
}

fn writeFunction(function: *assembly.Function, writer: *Writer, state: *State) Error!void {
    const name = state.identifiers.get(function.name).?;

    if (state.target.binary_format == .elf)
        try writer.print("    .type {s} @function\n", .{name});

    try state.target.writeGlobalDirective(name, function.global, writer);
    try writer.writeAll("    .text\n");
    try state.target.writeDecoratedSymbol(name, function.global, writer);
    try writer.writeAll(":\n    pushq %rbp\n    movq %rsp, %rbp\n");

    for (function.instructions.items) |instruction| {
        try writeInstruction(instruction, writer, state);
    }
}

const Helper = struct {
    writer: *Writer,
    state: *State,

    fn name(self: Helper, str: []const u8) Error!void {
        try self.writer.writeAll("    ");
        try self.writer.writeAll(str);
    }

    fn typeSuffix(self: Helper, ty: assembly.Type) Error!void {
        switch (ty) {
            .longword => try self.writer.writeAll("l"),
            .quadword => try self.writer.writeAll("q"),
            .single => try self.writer.writeAll("ss"),
            .double => try self.writer.writeAll("sd"),
        }
    }

    fn floatSuffix(ty: assembly.Type) []const u8 {
        return switch (ty) {
            .single => "ss",
            .double => "sd",
            else => unreachable,
        };
    }

    fn _writeOp(self: Helper, op: assembly.Operand, size: usize) Error!void {
        switch (op) {
            .imm => |i| try self.writer.print("${}", .{i}),
            .reg => |register| {
                if (register.xmmNumber()) |n| return self.writer.print("%xmm{}", .{n});

                const register_name: []const u8 = switch (register) {
                    .ax => switch (size) {
                        1 => "%al",
                        2 => "%ax",
                        4 => "%eax",
                        8 => "%rax",
                        else => unreachable,
                    },
                    .cx => switch (size) {
                        1 => "%cl",
                        2 => "%cx",
                        4 => "%ecx",
                        8 => "%rcx",
                        else => unreachable,
                    },
                    .dx => switch (size) {
                        1 => "%dl",
                        2 => "%dx",
                        4 => "%edx",
                        8 => "%rdx",
                        else => unreachable,
                    },
                    .di => switch (size) {
                        1 => "%dil",
                        2 => "%di",
                        4 => "%edi",
                        8 => "%rdi",
                        else => unreachable,
                    },
                    .si => switch (size) {
                        1 => "%sil",
                        2 => "%si",
                        4 => "%esi",
                        8 => "%rsi",
                        else => unreachable,
                    },
                    .r8 => switch (size) {
                        1 => "%r8b",
                        4 => "%r8d",
                        8 => "%r8",
                        else => unreachable,
                    },
                    .r9 => switch (size) {
                        1 => "%r9b",
                        4 => "%r9d",
                        8 => "%r9",
                        else => unreachable,
                    },
                    .r10 => switch (size) {
                        1 => "%r10b",
                        4 => "%r10d",
                        8 => "%r10",
                        else => unreachable,
                    },
                    .r11 => switch (size) {
                        1 => "%r11b",
                        4 => "%r11d",
                        8 => "%r11",
                        else => unreachable,
                    },
                    .r12 => switch (size) {
                        1 => "%r12b",
                        4 => "%r12d",
                        8 => "%r12",
                        else => unreachable,
                    },
                    .r13 => switch (size) {
                        1 => "%r13b",
                        4 => "%r13d",
                        8 => "%r13",
                        else => unreachable,
                    },
                    .r14 => switch (size) {
                        1 => "%r14b",
                        4 => "%r14d",
                        8 => "%r14",
                        else => unreachable,
                    },
                    .r15 => switch (size) {
                        1 => "%r15b",
                        4 => "%r15d",
                        8 => "%r15",
                        else => unreachable,
                    },
                    .stack_pointer => "%rsp",
                    else => unreachable,
                };

                try self.writer.writeAll(register_name);
            },
            .stack => |offset| try self.writer.print("{}(%rbp)", .{offset}),
            .data => |data_name| try self.writer.print("{s}(%rip)", .{self.state.identifiers.get(data_name).?}),
            .constant => |constant_name| {
                const name_str = self.state.identifiers.get(constant_name).?;
                switch (self.state.target.binary_format) {
                    .elf => try self.writer.print(".L{s}(%rip)", .{name_str}),
                    .mach => try self.writer.print("L{s}(%rip)", .{name_str}),
                }
            },
            .pseudo => unreachable,
        }
    }

    fn firstOp(self: Helper, op: assembly.Operand, ty: assembly.Type) Error!void {
        try self.writer.writeAll(" ");
        try self._writeOp(op, ty.sizeBytes());
    }

    fn firstOpSize(self: Helper, op: assembly.Operand, size: usize) Error!void {
        try self.writer.writeAll(" ");
        try self._writeOp(op, size);
    }

    fn nextOp(self: Helper, op: assembly.Operand, ty: assembly.Type) Error!void {
        try self.writer.writeAll(", ");
        try self._writeOp(op, ty.sizeBytes());
    }

    fn nextOpSize(self: Helper, op: assembly.Operand, size: usize) Error!void {
        try self.writer.writeAll(", ");
        try self._writeOp(op, size);
    }

    fn ops(self: Helper, operands: []const assembly.Operand, ty: assembly.Type) Error!void {
        if (operands.len == 0) return;

        try self.firstOp(operands[0], ty);
        for (operands[1..]) |op| {
            try self.nextOp(op, ty);
        }
    }

    fn newline(self: Helper) Error!void {
        try self.writer.writeAll("\n");
    }

    fn put(self: Helper, s: []const u8) Error!void {
        try self.writer.writeAll(s);
    }
};

fn writeInstruction(instruction: assembly.Instruction, writer: *Writer, state: *State) Error!void {
    const helper = Helper{ .writer = writer, .state = state };

    switch (instruction.tag) {
        .mov => |mov| {
            try helper.name("mov");
            try helper.typeSuffix(mov.ty);
            try helper.ops(&.{ mov.src, mov.dst }, mov.ty);
        },
        .ret => {
            try writer.writeAll("    movq %rbp, %rsp\n");
            try writer.writeAll("    popq %rbp\n");
            try writer.writeAll("    ret");
        },
        .unary => |u| {
            const name = switch (u.operator) {
                .bit_not => "not",
                .negate => "neg",
                .not => unreachable,
            };

            try helper.name(name);
            try helper.typeSuffix(u.ty);
            try helper.firstOp(u.operand, u.ty);
        },
        .binary => |b| {
            if (b.ty.isFloat() and b.operator == .bit_xor) {
                const suffix = switch (b.ty) {
                    .single => "ps",
                    .double => "pd",
                    else => unreachable,
                };

                try helper.name("xor");
                try helper.put(suffix);
                try helper.ops(&.{ b.src, b.dst }, b.ty);
            } else {
                const src_size = b.operator.srcSize() orelse b.ty.sizeBytes();
                const op_str = if (b.ty.isFloat())
                    b.operator.floatOpStr() orelse unreachable
                else
                    b.operator.intOpStr() orelse unreachable;

                try helper.name(op_str);
                try helper.typeSuffix(b.ty);
                try helper.firstOpSize(b.src, src_size);
                try helper.nextOp(b.dst, b.ty);
            }
        },
        .zero_out => |s| {
            const suffix = switch (s.ty) {
                .longword => "l",
                .quadword => "q",
                .single => "ps",
                .double => "pd",
            };

            try helper.name("xor");
            try helper.put(suffix);
            try helper.ops(&.{ s.operand, s.operand }, s.ty);
        },
        .div => |div| {
            try helper.name("div");
            try helper.typeSuffix(div.ty);
            try helper.firstOp(div.operand, div.ty);
        },
        .idiv => |idiv| {
            try helper.name("idiv");
            try helper.typeSuffix(idiv.ty);
            try helper.firstOp(idiv.operand, idiv.ty);
        },
        .cdq => |ty| switch (ty) {
            .longword => try helper.name("cdq"),
            .quadword => try helper.name("cqo"),
            else => std.debug.panic("cdq has no form for {s}", .{@tagName(ty)}),
        },
        .cmp => |cmp| {
            const name = if (cmp.ty.isFloat()) "ucomi" else "cmp";
            try helper.name(name);
            try helper.typeSuffix(cmp.ty);
            try helper.ops(&.{ cmp.lhs, cmp.rhs }, cmp.ty);
        },
        .jump => |target| {
            try helper.name("jmp");
            try helper.put(" ");

            const name = state.identifiers.get(target).?;
            try state.target.writeLocalLabel(name, writer);
        },
        .jump_cc => |jump| {
            const cc = jump.cc.format();
            try helper.name("j");
            try helper.put(cc);
            try helper.put(" ");

            const name = state.identifiers.get(jump.target).?;
            try state.target.writeLocalLabel(name, writer);
        },
        .set_cc => |set| {
            const cc = set.cc.format();
            try helper.name("set");
            try helper.put(cc);

            try helper.firstOpSize(set.operand, 1);
        },
        .label => |ident| {
            const name = state.identifiers.get(ident).?;
            try state.target.writeLocalLabel(name, writer);
            try helper.put(":");
        },
        .comment => |s| try writer.print("    # {s}", .{s}),
        .call => |ident| {
            try helper.name("call");
            try helper.put(" ");

            const attributes = state.symbols.get(ident).?.attributes;
            const name = state.identifiers.get(ident).?;
            try state.target.writeDecoratedSymbol(name, attributes.isGlobal(), writer);

            if (state.target.binary_format == .elf and !attributes.isDefined()) {
                try helper.put("@PLT");
            }
        },
        .push => |op| {
            try helper.name("pushq");
            try helper.firstOpSize(op, 8);
        },
        .movsx => |movsx| {
            try helper.name("movslq");
            try helper.firstOpSize(movsx.src, 4);
            try helper.nextOpSize(movsx.dst, 8);
        },
        // removed in "rewrite invalid constant operands"
        .movzx => unreachable,
        .convert => |convert| {
            if (convert.src_ty == convert.dst_ty) {
                try helper.name("mov");
                try helper.typeSuffix(convert.src_ty);
                try helper.firstOp(convert.src, convert.src_ty);
                try helper.nextOp(convert.dst, convert.dst_ty);
            } else if (convert.src_ty.isFloat() and convert.dst_ty.isFloat()) {
                try writer.print(
                    "    cvt{s}2{s}",
                    .{ Helper.floatSuffix(convert.src_ty), Helper.floatSuffix(convert.dst_ty) },
                );
                try helper.firstOp(convert.src, convert.src_ty);
                try helper.nextOp(convert.dst, convert.dst_ty);
            } else if (convert.src_ty.isFloat() and !convert.dst_ty.isFloat()) {
                try writer.print("    cvtt{s}2si", .{Helper.floatSuffix(convert.src_ty)});
                try helper.typeSuffix(convert.dst_ty);
                try helper.firstOp(convert.src, convert.src_ty);
                try helper.nextOp(convert.dst, convert.dst_ty);
            } else if (!convert.src_ty.isFloat() and convert.dst_ty.isFloat()) {
                try writer.print("    cvtsi2{s}", .{Helper.floatSuffix(convert.dst_ty)});
                try helper.typeSuffix(convert.src_ty);
                try helper.firstOp(convert.src, convert.src_ty);
                try helper.nextOp(convert.dst, convert.dst_ty);
            } else {
                std.debug.panic("invalid convert instruction {s} -> {s}", .{ @tagName(convert.src_ty), @tagName(convert.dst_ty) });
            }
        },
    }

    try helper.newline();
}

// TODO: write a convenience function that both writeConstant and writeVariable call, to remove biolerplate

fn writeConstant(constant: *assembly.StaticConstant, writer: *Writer, state: *State) Error!void {
    const name = state.identifiers.get(constant.name).?;
    try state.target.writeGlobalDirective(name, false, writer);
    try writer.writeAll("    .section .rodata\n");

    switch (state.target.binary_format) {
        .elf => try writer.print("    .align {}\n", .{constant.alignment}),
        .mach => try writer.print("    .literal {}\n    .balign {}\n", .{ constant.alignment, constant.alignment }),
    }

    try writer.writeAll("    ");
    try state.target.writeLocalLabel(name, writer);
    try writer.writeAll(":\n    ");
    try writeStaticInit(constant.init, writer);

    if (constant.alignment == 16) {
        const size_bytes = constant.init.sizeBytes();
        const padding_required = (16 - (size_bytes % 16)) % 16;
        try writer.print("\n    .zero {} # padding", .{padding_required});
    }
}

fn writeVariable(variable: *assembly.StaticVariable, writer: *Writer, state: *State) Error!void {
    const in_bss = variable.init.isZero() and !variable.init.isFloatingPoint();

    const name = state.identifiers.get(variable.name).?;
    try state.target.writeGlobalDirective(name, variable.global, writer);
    try writer.writeAll(if (in_bss) "    .bss\n" else "    .data\n");

    switch (state.target.binary_format) {
        .elf => try writer.print("    .align {}\n", .{variable.alignment}),
        .mach => try writer.print("    .literal {}\n    .balign {}\n", .{ variable.alignment, variable.alignment }),
    }

    try writer.writeAll("    ");
    try state.target.writeDecoratedSymbol(name, variable.global, writer);
    try writer.writeAll(":\n    ");

    if (in_bss) {
        try writer.print(".zero {}", .{variable.init.sizeBytes()});
    } else {
        try writeStaticInit(variable.init, writer);
    }

    if (variable.alignment == 16) {
        const size_bytes = variable.init.sizeBytes();
        const padding_required = (16 - (size_bytes % 16)) % 16;
        try writer.print("\n    .zero {} # padding", .{padding_required});
    }
}

fn writeStaticInit(init: lib.symbols.StaticInit, writer: *Writer) Error!void {
    switch (init) {
        .int => |i| try writer.print(".long {}", .{i}),
        .uint => |i| try writer.print(".long {}", .{i}),
        .long => |i| try writer.print(".quad {}", .{i}),
        .ulong => |i| try writer.print(".quad {}", .{i}),
        .float => |f| try writer.print(".long {} # {}", .{ @as(u32, @bitCast(f)), f }),
        .double => |f| try writer.print(".quad {} # {}", .{ @as(u64, @bitCast(f)), f }),
    }
}
