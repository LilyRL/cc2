const std = @import("std");
const lib = @import("../../root.zig");
const assembly = lib.assembly;

const fixups = @import("mod.zig");
const Replacement = fixups.Replacement;
const emit = fixups.emit;
const applyRewrites = fixups.applyRewrites;

const Instruction = assembly.Instruction;
const Operand = assembly.Operand;
const Type = assembly.Type;
const BinOp = assembly.BinOp;

const r10: Operand = .{ .reg = .r10 };
const r11: Operand = .{ .reg = .r11 };
const xmm10: Operand = .{ .reg = .xmm10 };
const xmm11: Operand = .{ .reg = .xmm11 };

fn scratch(ty: Type) Operand {
    return if (ty.isFloat()) xmm11 else r10;
}

fn secondScratch(ty: Type) Operand {
    return if (ty.isFloat()) xmm10 else r11;
}

fn cantHaveDoubleMemory(op: BinOp) bool {
    return switch (op) {
        .add, .sub, .bit_and, .bit_xor, .bit_or => true,
        else => false,
    };
}

fn doubleMemoryReplacement(current: Instruction.Tag) Replacement {
    var result = Replacement{};

    switch (current) {
        .set_cc => |s| if (s.operand.isMemory()) {
            result.add(emit.setCC(s.cc, r11));
            // we have to zero out the register, but can't use xor because that clobbers flags
            // stupid
            result.add(emit.binary(.longword, .bit_and, .{ .imm = 0xff }, r11));
            result.add(emit.mov(.longword, r11, s.operand));
        },
        .mov => |m| if (m.src.isMemory() and m.dst.isMemory()) {
            const reg = scratch(m.ty);
            result.add(emit.mov(m.ty, m.src, reg));
            result.add(emit.mov(m.ty, reg, m.dst));
        },
        .zero_out => |z| if (z.operand.isMemory()) {
            const reg = scratch(z.ty);
            result.add(emit.zeroOut(z.ty, reg));
            result.add(emit.mov(z.ty, reg, z.operand));
        },
        .binary => |b| {
            if (b.operator == .bit_xor and (b.src.isMemory() or b.dst.isMemory())) {
                const reg = scratch(b.ty);
                const reg2 = secondScratch(b.ty);
                result.add(emit.binary(b.ty, .bit_xor, b.src, reg));
                result.add(emit.mov(b.ty, reg, reg2));
                result.add(emit.mov(b.ty, reg2, b.dst));
            } else if (cantHaveDoubleMemory(b.operator) and b.src.isMemory() and b.dst.isMemory()) {
                const reg = scratch(b.ty);
                result.add(emit.binary(b.ty, b.operator, b.src, reg));
                result.add(emit.mov(b.ty, reg, b.dst));
            } else if (b.operator.isShift() and b.src.isMemory()) {
                // cnt must be in %ecx
                result.add(emit.mov(b.ty, b.src, .{ .reg = .cx }));
                result.add(emit.binary(b.ty, b.operator, .{ .reg = .cx }, b.dst));
            }
        },
        .cmp => |c| {
            if (c.lhs.isMemory() and c.rhs.isMemory()) {
                const reg = scratch(c.ty);
                result.add(emit.mov(c.ty, c.lhs, reg));
                result.add(emit.cmp(c.ty, reg, c.rhs));
            } else if (c.rhs == .imm) {
                result.add(emit.mov(c.ty, c.rhs, r11));
                result.add(emit.cmp(c.ty, c.lhs, r11));
            }
        },
        .convert => |c| if (c.dst.isMemory()) {
            const reg = scratch(c.dst_ty);
            result.add(emit.convert(c.src, c.src_ty, reg, c.dst_ty));
            result.add(emit.mov(c.dst_ty, reg, c.dst));
        },
        .movsx => |m| {
            if (m.src == .imm) {
                result.add(emit.mov(.longword, m.src, r10));
                if (m.dst.isMemory()) {
                    result.add(emit.movsx(r10, r11));
                    result.add(emit.mov(.quadword, r11, m.dst));
                } else {
                    result.add(emit.movsx(r10, m.dst));
                }
            } else if (m.dst.isMemory()) {
                result.add(emit.movsx(m.src, r11));
                result.add(emit.mov(.quadword, r11, m.dst));
            }
        },
        else => {},
    }

    return result;
}

fn floatMemoryDstReplacement(current: Instruction.Tag) Replacement {
    var result = Replacement{};

    switch (current) {
        .binary => |b| {
            if (b.ty.isFloat() and b.dst.isMemory()) {
                if (b.operator == .bit_xor) {
                    const reg = scratch(b.ty);
                    const reg2 = secondScratch(b.ty);
                    result.add(emit.binary(b.ty, .bit_xor, b.src, reg));
                    result.add(emit.mov(b.ty, b.dst, reg2));
                    result.add(emit.binary(b.ty, b.operator, b.src, reg2));
                    result.add(emit.mov(b.ty, reg2, b.dst));
                } else {
                    const reg = secondScratch(b.ty);
                    result.add(emit.mov(b.ty, b.dst, reg));
                    result.add(emit.binary(b.ty, b.operator, b.src, reg));
                    result.add(emit.mov(b.ty, reg, b.dst));
                }
            }
        },
        .cmp => |c| if (c.ty.isFloat() and c.rhs.isMemory()) {
            // so we dont clobber the double memory rule already applied
            const reg = if (std.meta.eql(c.lhs, scratch(c.ty))) secondScratch(c.ty) else scratch(c.ty);
            result.add(emit.mov(c.ty, c.rhs, reg));
            result.add(emit.cmp(c.ty, c.lhs, reg));
        },
        .zero_out => |z| if (z.ty.isFloat() and z.operand.isMemory()) {
            const reg = scratch(z.ty);
            result.add(emit.zeroOut(z.ty, reg));
            result.add(emit.mov(z.ty, reg, z.operand));
        },
        else => {},
    }

    return result;
}

fn imulMemoryDstReplacement(current: Instruction.Tag) Replacement {
    var result = Replacement{};

    switch (current) {
        .binary => |b| if (b.operator == .mul and !b.ty.isFloat() and b.dst.isMemory()) {
            result.add(emit.mov(b.ty, b.dst, r11));
            result.add(emit.binary(b.ty, b.operator, b.src, r11));
            result.add(emit.mov(b.ty, r11, b.dst));
        },
        else => {},
    }

    return result;
}

fn constantOperandReplacement(current: Instruction.Tag) Replacement {
    var result = Replacement{};

    switch (current) {
        .idiv => |d| if (d.operand == .imm) {
            result.add(emit.mov(d.ty, d.operand, r10));
            result.add(emit.idiv(d.ty, r10));
        },
        .div => |d| if (d.operand == .imm) {
            result.add(emit.mov(d.ty, d.operand, r10));
            result.add(emit.div(d.ty, r10));
        },
        .movzx => |m| {
            if (m.dst == .reg) {
                result.add(emit.mov(.longword, m.src, m.dst));
            } else {
                result.add(emit.mov(.longword, m.src, r11));
                result.add(emit.mov(.quadword, r11, m.dst));
            }
        },
        .cmp => |c| if (c.ty.isFloat() and c.lhs == .imm) {
            const reg = scratch(c.ty);
            result.add(emit.mov(c.ty, c.lhs, reg));
            result.add(emit.cmp(c.ty, reg, c.rhs));
        },
        .convert => |c| if (c.src == .imm) {
            result.add(emit.mov(c.src_ty, c.src, r10));
            result.add(emit.convert(r10, c.src_ty, c.dst, c.dst_ty));
        },
        else => {},
    }

    return result;
}

pub fn rewriteInvalidDoubleMemoryInstructions(function: *assembly.Function, state: *lib.State) assembly.Error!void {
    return applyRewrites(function, state, doubleMemoryReplacement);
}

pub fn rewriteInvalidFloatMemoryDst(function: *assembly.Function, state: *lib.State) assembly.Error!void {
    return applyRewrites(function, state, floatMemoryDstReplacement);
}

pub fn rewriteInvalidImulMemoryDst(function: *assembly.Function, state: *lib.State) assembly.Error!void {
    return applyRewrites(function, state, imulMemoryDstReplacement);
}

pub fn rewriteInvalidConstantOperands(function: *assembly.Function, state: *lib.State) assembly.Error!void {
    return applyRewrites(function, state, constantOperandReplacement);
}
