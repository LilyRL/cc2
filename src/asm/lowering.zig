const helper = @import("helper.zig");
const lib = @import("../root.zig");
const mod = @import("mod.zig");
const std = @import("std");

pub const Error = mod.Error;
const Program = mod.Program;
const ConstantMap = mod.ConstantMap;
const Function = mod.Function;
const StaticVariable = mod.StaticVariable;
const Register = mod.Register;
const Operand = mod.Operand;
const Type = mod.Type;
const CondCode = mod.CondCode;
const UnaryOp = mod.UnaryOp;
const BinOp = mod.BinOp;
const Instructions = helper.Instructions;

const int_arg_registers: [6]Register = .{ .di, .si, .dx, .cx, .r8, .r9 };
const float_arg_registers: [8]Register = .{ .xmm0, .xmm1, .xmm2, .xmm3, .xmm4, .xmm5, .xmm6, .xmm7 };

const double_to_uint_upper_bound: lib.Constant = .{ .double = 9_223_372_036_854_775_808.0 };
const float_to_uint_upper_bound: lib.Constant = .{ .float = 9_223_372_036_854_775_808.0 };
const uint_upper_bound: Operand = .{ .imm = @bitCast(@as(u64, 9223372036854775808)) };

const ax: Operand = .{ .reg = .ax };
const dx: Operand = .{ .reg = .dx };
const r10: Operand = .{ .reg = .r10 };
const r11: Operand = .{ .reg = .r11 };
const r12: Operand = .{ .reg = .r12 };

// float conversions
const xmm8: Operand = .{ .reg = .xmm8 };
// jump if zero
const xmm9: Operand = .{ .reg = .xmm9 };
const xmm10: Operand = .{ .reg = .xmm10 };

pub fn lowerProgram(tacky: *const lib.tacky.Program, state: *lib.State) Error!Program {
    var constants = ConstantMap.init(state.gpa);
    errdefer constants.deinit();
    var functions = std.ArrayList(Function).empty;
    errdefer functions.deinit(state.gpa);
    var variables = std.ArrayList(StaticVariable).empty;
    errdefer variables.deinit(state.gpa);

    for (tacky.declarations.items) |top_level| {
        switch (top_level) {
            .function => |f| try functions.append(state.gpa, try lowerFunction(f, &constants, state)),
            .variable => |v| try variables.append(state.gpa, lowerStaticVariable(v)),
        }
    }

    return .{
        .constants = constants,
        .functions = functions,
        .variables = variables,
    };
}

fn lowerStaticVariable(tacky: lib.tacky.StaticVariable) StaticVariable {
    return .{
        .alignment = tacky.ty.alignment(),
        .global = tacky.global,
        .init = tacky.init,
        .name = tacky.name,
    };
}

fn lowerFunction(tacky: lib.tacky.Function, constants: *ConstantMap, state: *lib.State) Error!Function {
    const Classifier = struct {
        fn value(param: lib.ast.FunctionParameter) lib.tacky.Value {
            return .{ .variable = param.name };
        }

        fn isFloat(param: lib.ast.FunctionParameter, _: *lib.State) bool {
            return param.ty.isFloatingPoint();
        }
    };

    var out = Instructions.new(state, constants);
    const args = try classifyArguements(lib.ast.FunctionParameter, tacky.params, state, Classifier.value, Classifier.isFloat);

    for (args.int, 0..) |param, i| {
        const ty = param.ty(&state.symbols).toAsmType();
        const operand = try out.lowerValue(param);
        try out.mov(ty, .{ .reg = int_arg_registers[i] }, operand);
    }

    for (args.float, 0..) |param, i| {
        const ty = param.ty(&state.symbols).toAsmType();
        const operand = try out.lowerValue(param);
        try out.mov(ty, .{ .reg = float_arg_registers[i] }, operand);
    }

    for (args.stack, 0..) |param, i| {
        const ty = param.ty(&state.symbols).toAsmType();
        const offset = 8 * i + 16;
        const operand = try out.lowerValue(param);
        try out.mov(ty, .stack(@intCast(offset)), operand);
    }

    for (tacky.body.items) |instruction| {
        try lowerInstruction(instruction, &out);
    }

    return .{
        .name = tacky.name,
        .instructions = out.list,
        .global = tacky.global,
    };
}

const BoolCombine = enum { @"and", @"or" };

fn setFloatBool(
    out: *Instructions,
    dst: Operand,
    base: CondCode,
    parity: CondCode,
    combine: BoolCombine,
    dst_ty: Type,
) Error!void {
    try out.mov(.longword, .{ .imm = 0 }, r11);
    try out.mov(.longword, .{ .imm = 0 }, r12);
    try out.setCC(base, r11);
    try out.setCC(parity, r12);
    try out.binary(.longword, switch (combine) {
        .@"and" => .bit_and,
        .@"or" => .bit_or,
    }, r12, r11);
    try out.mov(dst_ty, r11, dst);
}

fn lowerJump(out: *Instructions, condition: lib.tacky.Value, target: lib.Identifier, cc: CondCode) Error!void {
    const ty = out.valueType(condition);
    const operand = try out.lowerValue(condition);

    if (ty.isFloat()) {
        try out.zeroOut(ty, xmm9);
        try out.cmp(ty, operand, xmm9);

        switch (cc) {
            // if x == 0 or !parity
            .eq => {
                const skip = try out.newLabel("float_jz_skip");
                try out.jumpCC(.p, skip);
                try out.jumpCC(.eq, target);
                try out.label(skip);
            },
            // if x != 0 or parity
            .ne => {
                try out.jumpCC(.ne, target);
                try out.jumpCC(.p, target);
            },
            else => unreachable,
        }

        return;
    }

    try out.cmp(ty, .{ .imm = 0 }, operand);
    try out.jumpCC(cc, target);
}

fn lowerInstruction(tacky: lib.tacky.Instruction, out: *Instructions) Error!void {
    out.current_span = tacky.span;

    switch (tacky.tag) {
        .ret => |val| {
            const ty = out.valueType(val);
            const register: Register = if (ty.isFloat()) .xmm0 else .ax;
            const operand = try out.lowerValue(val);
            try out.mov(ty, operand, .{ .reg = register });
            try out.ret();
        },
        .load => |load| {
            const ty = out.valueType(load.dst);
            const src = try out.lowerValue(load.src);
            const dst = try out.lowerValue(load.dst);
            try out.mov(.quadword, src, ax);
            try out.mov(ty, .{ .memory = .{ .reg = .ax, .offset = 0 } }, dst);
        },
        .store => |store| {
            const ty = out.valueType(store.src);
            const src = try out.lowerValue(store.src);
            const dst = try out.lowerValue(store.dst);
            try out.mov(.quadword, dst, ax);
            try out.mov(ty, src, .{ .memory = .{ .reg = .ax, .offset = 0 } });
        },
        .get_addr => |get_addr| {
            const src = try out.lowerValue(get_addr.src);
            const dst = try out.lowerValue(get_addr.dst);
            try out.lea(.quadword, src, dst);
        },
        .unary => |u| {
            const ty = out.valueType(u.src);
            const src = try out.lowerValue(u.src);
            const dst = try out.lowerValue(u.dst);

            if (u.op == .not) {
                const dst_ty = out.valueType(u.dst);
                const zero = try out.zero(ty);

                try out.cmp(ty, zero, src);

                if (ty.isFloat()) {
                    try setFloatBool(out, dst, .eq, .np, .@"and", dst_ty);
                } else {
                    try out.mov(dst_ty, zero, dst);
                    try out.setCC(.eq, dst);
                }
            } else if (u.op == .negate and ty.isFloat()) {
                const neg_zero = blk: {
                    const c: lib.Constant = switch (ty) {
                        .single => .{ .float = -0.0 },
                        .double => .{ .double = -0.0 },
                        else => unreachable,
                    };
                    // alignment 16 required for xor
                    break :blk try out.constantOperand(c, 16, "neg_zero");
                };

                try out.mov(ty, src, dst);
                try out.xor(ty, neg_zero, dst);
            } else {
                try out.mov(ty, src, dst);
                try out.unary(ty, lowerUnaryOperator(u.op), dst);
            }
        },
        .binary => |b| {
            const is_signed_int = b.lhs.ty(&out.state.symbols).isSignedInteger();
            const is_float = b.lhs.ty(&out.state.symbols).isFloatingPoint();
            const ty = out.valueType(b.lhs);
            const lhs = try out.lowerValue(b.lhs);
            const rhs = try out.lowerValue(b.rhs);
            const dst = try out.lowerValue(b.dst);

            switch (b.op) {
                .div, .mod => {
                    if (is_float) {
                        if (b.op == .div) {
                            try out.mov(ty, lhs, xmm10);
                            try out.binary(ty, .fdiv, rhs, xmm10);
                            try out.mov(ty, xmm10, dst);
                        } else {
                            @panic("remainder on floats is invalid");
                        }
                    } else {
                        const reg: Register = switch (b.op) {
                            .div => .ax,
                            .mod => .dx,
                            else => unreachable,
                        };

                        try out.mov(ty, lhs, ax);

                        if (is_signed_int) {
                            try out.cdq(ty);
                            try out.idiv(ty, rhs);
                        } else {
                            try out.zeroOut(ty, dx);
                            try out.div(ty, rhs);
                        }

                        try out.mov(ty, .{ .reg = reg }, dst);
                    }
                },
                .gt, .lt, .ge, .le, .eq, .ne => {
                    try out.cmp(ty, rhs, lhs);

                    if (is_float) {
                        switch (b.op) {
                            .gt => try out.setCC(.a, dst),
                            .ge => try out.setCC(.ae, dst),
                            .lt => try setFloatBool(out, dst, .b, .np, .@"and", .longword),
                            .le => try setFloatBool(out, dst, .be, .np, .@"and", .longword),
                            .eq => try setFloatBool(out, dst, .eq, .np, .@"and", .longword),
                            .ne => try setFloatBool(out, dst, .ne, .p, .@"or", .longword),
                            else => unreachable,
                        }
                    } else {
                        const cond_code: CondCode = switch (b.op) {
                            .gt => if (is_signed_int) .gt else .a,
                            .ge => if (is_signed_int) .ge else .ae,
                            .lt => if (is_signed_int) .lt else .b,
                            .le => if (is_signed_int) .le else .be,
                            .eq => .eq,
                            .ne => .ne,
                            else => unreachable,
                        };

                        try out.setCC(cond_code, dst);
                    }
                },
                else => {
                    const operator: BinOp = switch (b.op) {
                        .shl => if (is_signed_int) .sal else .shl,
                        .shr => if (is_signed_int) .sar else .shr,
                        .add => .add,
                        .sub => .sub,
                        .mul => .mul,
                        .bit_and => .bit_and,
                        .bit_xor => .bit_xor,
                        .bit_or => .bit_or,
                        else => unreachable,
                    };

                    try out.mov(ty, lhs, dst);
                    try out.binary(ty, operator, rhs, dst);
                },
            }
        },
        .label => |name| try out.label(name),
        .jmp => |label| try out.jump(label),
        .jz => |jump| try lowerJump(out, jump.cond, jump.target, .eq),
        .jnz => |jump| try lowerJump(out, jump.cond, jump.target, .ne),
        .copy => |copy| {
            const ty = out.valueType(copy.src);
            const src = try out.lowerValue(copy.src);
            const dst = try out.lowerValue(copy.dst);
            try out.mov(ty, src, dst);
        },
        .comment => |s| try out.comment(s),
        .call => |func| {
            const Classifier = struct {
                fn valueOf(v: lib.tacky.Value) lib.tacky.Value {
                    return v;
                }

                fn isFloat(v: lib.tacky.Value, state: *lib.State) bool {
                    return v.ty(&state.symbols).isFloatingPoint();
                }
            };

            const args = try classifyArguements(lib.tacky.Value, func.args, out.state, Classifier.valueOf, Classifier.isFloat);

            // TODO: this assumes that all values are 32 bits, fine for now but always be on the lookout
            // comment above makes it sound like this shouldn't be working but it is. im going to leave it for now
            const stack_padding: usize = if (args.stack.len % 2 == 0) 0 else 8;
            if (stack_padding != 0) try out.allocateStack(stack_padding);

            const bytes_to_remove = 8 * args.stack.len + stack_padding;

            for (args.int, 0..) |arg, i| {
                const reg = int_arg_registers[i];
                const ty = out.valueType(arg);
                const operand = try out.lowerValue(arg);
                try out.mov(ty, operand, .{ .reg = reg });
            }

            for (args.float, 0..) |arg, i| {
                const reg = float_arg_registers[i];
                const ty = out.valueType(arg);
                const operand = try out.lowerValue(arg);
                try out.mov(ty, operand, .{ .reg = reg });
            }

            var stack_iter = std.mem.reverseIterator(args.stack);
            while (stack_iter.next()) |arg| {
                const ty = out.valueType(arg);
                const operand = try out.lowerValue(arg);

                if (operand == .reg or operand == .imm or ty.sizeBytes() == 8) {
                    try out.push(operand);
                } else {
                    try out.mov(ty, operand, ax);
                    try out.push(ax);
                }
            }

            try out.call(func.name);

            if (bytes_to_remove != 0) try out.deallocateStack(bytes_to_remove);
            const return_type = out.valueType(func.dst);
            const dst = try out.lowerValue(func.dst);

            if (return_type.isFloat()) {
                try out.mov(return_type, .{ .reg = .xmm0 }, dst);
            } else {
                try out.mov(return_type, ax, dst);
            }
        },
        .sign_extend => |s| {
            const src = try out.lowerValue(s.src);
            const dst = try out.lowerValue(s.dst);
            try out.movsx(src, dst);
        },
        .zero_extend => |z| {
            const src = try out.lowerValue(z.src);
            const dst = try out.lowerValue(z.dst);
            try out.movzx(src, dst);
        },
        .truncate => |t| {
            const src = try out.lowerValue(t.src);
            const dst = try out.lowerValue(t.dst);
            try out.mov(.longword, src, dst);
        },
        .convert => |s| {
            const src_type = s.src.ty(&out.state.symbols);
            const dst_type = s.dst.ty(&out.state.symbols);
            const src = try out.lowerValue(s.src);
            const dst = try out.lowerValue(s.dst);
            const src_asm_type = src_type.toAsmType();
            const dst_asm_type = dst_type.toAsmType();

            if (src_type.isFloatingPoint() and dst_type.isFloatingPoint()) {
                try out.convert(src, src_asm_type, dst, dst_asm_type);
                return;
            }

            if (src_type.isSignedInteger() and dst_type.isFloatingPoint()) {
                try out.convert(src, src_asm_type, dst, dst_asm_type);
                return;
            }

            if (src_type.isFloatingPoint() and dst_type.isSignedInteger()) {
                try out.convert(src, src_asm_type, dst, dst_asm_type);
                return;
            }

            if (src_type == .uint and dst_type.isFloatingPoint()) {
                // extend to long and then convert it
                // cvtsi2sx reads numbers as two's complement form, so for this case we can just extend it so that the sign bit is always 0
                try out.movzx(src, ax);
                try out.convert(ax, .quadword, dst, dst_asm_type);

                return;
            }

            if (src_type == .ulong and dst_type.isFloatingPoint()) {
                // check if src can be represented by a signed long,
                // if it can: convert it normally
                // if it can't: (
                //     the number is extremely big, and the gaps between numbers this big that floats can represent is like 1000.
                //     we halve the number, rounding to odd, convert it, and then double it again.
                //     rounding to odd prevents some double rounding or something.
                //
                //     explaination of why this rounds to odd is on page 321-4 of 'Writing a C compiler'
                // )

                const asm_float_type = dst_type.toAsmType();
                const out_of_range_label = try out.newLabel("float_conversion_out_of_range");
                const end_label = try out.newLabel("float_convert_end");

                try out.cmp(.quadword, .{ .imm = 0 }, src);
                try out.jumpCC(.lt, out_of_range_label);
                try out.convert(src, src_asm_type, dst, asm_float_type);
                try out.jump(end_label);

                try out.label(out_of_range_label);
                try out.mov(.quadword, src, r11);
                try out.binary(.quadword, .shr, .{ .imm = 1 }, r11);

                if (out.state.target.accurate_float_conversions) {
                    try out.mov(.quadword, src, r10);
                    try out.binary(.quadword, .bit_and, .{ .imm = 1 }, r10);
                    try out.binary(.quadword, .bit_or, r10, r11);
                }

                try out.convert(r11, src_asm_type, xmm9, asm_float_type);
                try out.binary(asm_float_type, .add, xmm9, xmm9);
                try out.mov(asm_float_type, xmm9, dst);

                try out.label(end_label);

                return;
            }

            if (src_type.isFloatingPoint() and dst_type == .uint) {
                try out.convert(src, src_asm_type, r10, .quadword);
                try out.mov(.longword, r10, dst);

                return;
            }

            if (src_type.isFloatingPoint() and dst_type == .ulong) {
                // check if it is within the bounds of a signed long,
                //     if it is: convert it directly
                //     if it isnt: subtract the upper bound, convert, then add it back after

                const float_type = src_type.toAsmType();
                const upper_bound = try out.constantOperand(
                    switch (float_type) {
                        .single => float_to_uint_upper_bound,
                        .double => double_to_uint_upper_bound,
                        else => unreachable,
                    },
                    8,
                    "upper_bound",
                );

                const out_of_range_label = try out.newLabel("out_of_range");
                const end_label = try out.newLabel("float_to_uint_end");

                try out.cmp(float_type, upper_bound, src);
                try out.jumpCC(.ae, out_of_range_label);

                try out.convert(src, float_type, dst, dst_asm_type);
                try out.jump(end_label);

                try out.label(out_of_range_label);
                try out.mov(float_type, src, xmm8);
                try out.binary(float_type, .sub, upper_bound, xmm8);
                try out.convert(xmm8, float_type, dst, dst_asm_type);
                try out.mov(.quadword, uint_upper_bound, dx);
                try out.binary(.quadword, .add, dx, dst);
                try out.label(end_label);

                return;
            }

            // std.debug.panic("unhandled conversion from {s} -> {s}", .{ @tagName(src_type), @tagName(dst_type) });
        },
    }
}

fn lowerUnaryOperator(op: lib.ast.UnaryOperator) UnaryOp {
    return switch (op) {
        .bitwise_not => .bit_not,
        .negate => .negate,
        .not => .not,
    };
}

const ClassifiedArguements = struct {
    int: []lib.tacky.Value,
    float: []lib.tacky.Value,
    stack: []lib.tacky.Value,
};

fn classifyArguements(
    T: type,
    args: []const T,
    state: *lib.State,
    valueFn: fn (T) lib.tacky.Value,
    isFloatFn: fn (T, *lib.State) bool,
) Error!ClassifiedArguements {
    const int_regs = 6;
    const float_regs = 8;

    var counts: struct { int: usize = 0, float: usize = 0, stack: usize = 0 } = .{};
    for (args) |arg| {
        if (isFloatFn(arg, state)) {
            if (counts.float < float_regs) {
                counts.float += 1;
            } else {
                counts.stack += 1;
            }
        } else {
            if (counts.int < int_regs) {
                counts.int += 1;
            } else {
                counts.stack += 1;
            }
        }
    }

    var result: ClassifiedArguements = .{
        .int = try state.arena.alloc(lib.tacky.Value, counts.int),
        .float = try state.arena.alloc(lib.tacky.Value, counts.float),
        .stack = try state.arena.alloc(lib.tacky.Value, counts.stack),
    };

    var next: struct { int: usize = 0, float: usize = 0, stack: usize = 0 } = .{};
    for (args) |arg| {
        const value = valueFn(arg);

        if (isFloatFn(arg, state)) {
            if (next.float < float_regs) {
                result.float[next.float] = value;
                next.float += 1;
            } else {
                result.stack[next.stack] = value;
                next.stack += 1;
            }
        } else {
            if (next.int < int_regs) {
                result.int[next.int] = value;
                next.int += 1;
            } else {
                result.stack[next.stack] = value;
                next.stack += 1;
            }
        }
    }

    return result;
}
