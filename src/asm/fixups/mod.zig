const lib = @import("../../root.zig");
const std = @import("std");
const assembly = lib.assembly;

const immediates = @import("immidiates.zig");
const operands = @import("operands.zig");
const stack = @import("stack.zig");

const Instruction = assembly.Instruction;
const Operand = assembly.Operand;
const Type = assembly.Type;
const BinOp = assembly.BinOp;

const max_replacement_len = 4;

pub const Replacement = struct {
    tags: [max_replacement_len]Instruction.Tag = undefined,
    len: usize = 0,

    pub fn add(self: *Replacement, tag: Instruction.Tag) void {
        std.debug.assert(self.len < self.tags.len);
        self.tags[self.len] = tag;
        self.len += 1;
    }
};

pub const emit = struct {
    pub fn lea(ty: Type, src: Operand, dst: Operand) Instruction.Tag {
        return .{ .lea = .{ .ty = ty, .src = src, .dst = dst } };
    }

    pub fn mov(ty: Type, src: Operand, dst: Operand) Instruction.Tag {
        return .{ .mov = .{ .ty = ty, .src = src, .dst = dst } };
    }

    pub fn movsx(src: Operand, dst: Operand) Instruction.Tag {
        return .{ .movsx = .{ .src = src, .dst = dst } };
    }

    pub fn binary(ty: Type, operator: BinOp, src: Operand, dst: Operand) Instruction.Tag {
        return .{ .binary = .{ .ty = ty, .operator = operator, .src = src, .dst = dst } };
    }

    pub fn zeroOut(ty: Type, operand: Operand) Instruction.Tag {
        return .{ .zero_out = .{ .ty = ty, .operand = operand } };
    }

    pub fn cmp(ty: Type, lhs: Operand, rhs: Operand) Instruction.Tag {
        return .{ .cmp = .{ .ty = ty, .lhs = lhs, .rhs = rhs } };
    }

    pub fn idiv(ty: Type, operand: Operand) Instruction.Tag {
        return .{ .idiv = .{ .ty = ty, .operand = operand } };
    }

    pub fn div(ty: Type, operand: Operand) Instruction.Tag {
        return .{ .div = .{ .ty = ty, .operand = operand } };
    }

    pub fn setCC(cc: assembly.CondCode, operand: Operand) Instruction.Tag {
        return .{ .set_cc = .{ .cc = cc, .operand = operand } };
    }

    pub fn push(operand: Operand) Instruction.Tag {
        return .{ .push = operand };
    }

    pub fn convert(src: Operand, src_ty: Type, dst: Operand, dst_ty: Type) Instruction.Tag {
        return .{ .convert = .{ .src = src, .src_ty = src_ty, .dst = dst, .dst_ty = dst_ty } };
    }
};

pub fn applyRewrites(
    function: *assembly.Function,
    state: *lib.State,
    comptime rewrite: fn (Instruction.Tag) Replacement,
) assembly.Error!void {
    var i: usize = 0;

    while (i < function.instructions.items.len) {
        const replacement = rewrite(function.instructions.items[i].tag);
        if (replacement.len == 0) {
            i += 1;
            continue;
        }

        const span = function.instructions.items[i].span;
        var buffer: [max_replacement_len]Instruction = undefined;
        for (replacement.tags[0..replacement.len], 0..) |tag, n| {
            buffer[n] = .{ .tag = tag, .span = span };
        }

        try function.instructions.replaceRange(state.gpa, i, 1, buffer[0..replacement.len]);
        i += replacement.len;
    }
}

pub const Stage = struct {
    name: []const u8,
    run: *const fn (*assembly.Function, *lib.State) assembly.Error!void,
};

pub const stages = [_]Stage{
    .{ .name = "replace pseudoregisters", .run = stack.replacePseudoregisters },
    .{ .name = "rewrite invalid memory operands", .run = operands.rewriteInvalidMemoryInstructions },
    .{ .name = "rewrite invalid float memory dst", .run = operands.rewriteInvalidFloatMemoryDst },
    .{ .name = "rewrite invalid imul memory dst", .run = operands.rewriteInvalidImulMemoryDst },
    .{ .name = "rewrite invalid constant operands", .run = operands.rewriteInvalidConstantOperands },
    .{ .name = "rewrite large immediate values", .run = immediates.rewriteLargeImmValues },
    .{ .name = "truncate movl immediate values", .run = immediates.truncateMovlImmValue },
};

pub fn applyFixups(program: *assembly.Program, state: *lib.State) assembly.Error!void {
    for (program.functions.items) |*func| {
        for (stages) |stage| {
            try stage.run(func, state);
        }
    }
}
