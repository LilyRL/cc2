const lib = @import("../../root.zig");
const assembly = lib.assembly;

const fixups = @import("mod.zig");
const Replacement = fixups.Replacement;
const emit = fixups.emit;
const applyRewrites = fixups.applyRewrites;

const Instruction = assembly.Instruction;
const Operand = assembly.Operand;
const canFitInI32 = assembly.canFitInI32;

const r10: Operand = .{ .reg = .r10 };

fn largeImmReplacement(current: Instruction.Tag) Replacement {
    var result = Replacement{};

    switch (current) {
        .mov => |m| if (m.ty == .quadword and m.dst.isMemory() and m.src == .imm and !canFitInI32(m.src.imm)) {
            result.add(emit.mov(m.ty, m.src, r10));
            result.add(emit.mov(m.ty, r10, m.dst));
        },
        .binary => |b| if (b.ty == .quadword and b.operator.cantHaveLargeImm() and b.src == .imm and !canFitInI32(b.src.imm)) {
            result.add(emit.mov(b.ty, b.src, r10));
            result.add(emit.binary(b.ty, b.operator, r10, b.dst));
        },
        .cmp => |c| if (c.ty == .quadword and c.lhs == .imm and !canFitInI32(c.lhs.imm)) {
            result.add(emit.mov(c.ty, c.lhs, r10));
            result.add(emit.cmp(c.ty, r10, c.rhs));
        },
        .push => |operand| if (operand == .imm and !canFitInI32(operand.imm)) {
            result.add(emit.mov(.quadword, operand, r10));
            result.add(emit.push(r10));
        },
        else => {},
    }

    return result;
}

pub fn rewriteLargeImmValues(function: *assembly.Function, state: *lib.State) assembly.Error!void {
    return applyRewrites(function, state, largeImmReplacement);
}

pub fn truncateMovlImmValue(function: *assembly.Function, _: *lib.State) assembly.Error!void {
    for (function.instructions.items) |*instruction| {
        switch (instruction.tag) {
            .mov => |*m| if (m.ty == .longword and m.src == .imm and !canFitInI32(m.src.imm)) {
                m.src.imm = @as(i64, @as(i32, @truncate(m.src.imm)));
            },
            else => {},
        }
    }
}
