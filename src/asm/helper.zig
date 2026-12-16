const std = @import("std");
const lib = @import("../root.zig");
const mod = @import("mod.zig");

const Instruction = mod.Instruction;
const ConstantMap = mod.ConstantMap;
const Error = mod.Error;
const Type = mod.Type;
const Operand = mod.Operand;
const CondCode = mod.CondCode;
const UnaryOp = mod.UnaryOp;
const BinOp = mod.BinOp;

pub const Instructions = struct {
    list: std.ArrayList(Instruction),
    constants: *ConstantMap,
    gpa: std.mem.Allocator,
    current_span: lib.Span,
    state: *lib.State,

    const Self = @This();

    pub fn new(state: *lib.State, constants: *ConstantMap) Self {
        return .{
            .list = .empty,
            .constants = constants,
            .gpa = state.gpa,
            .current_span = .dummy(),
            .state = state,
        };
    }

    pub fn addTag(self: *Self, tag: Instruction.Tag) Error!void {
        try self.list.append(self.gpa, .{
            .span = self.current_span,
            .tag = tag,
        });
    }

    pub fn lea(self: *Self, ty: Type, src: Operand, dst: Operand) Error!void {
        try self.addTag(.{ .lea = .{ .ty = ty, .src = src, .dst = dst } });
    }

    pub fn mov(self: *Self, ty: Type, src: Operand, dst: Operand) Error!void {
        try self.addTag(.{ .mov = .{ .ty = ty, .src = src, .dst = dst } });
    }

    pub fn movsx(self: *Self, src: Operand, dst: Operand) Error!void {
        try self.addTag(.{ .movsx = .{ .src = src, .dst = dst } });
    }

    pub fn movzx(self: *Self, src: Operand, dst: Operand) Error!void {
        try self.addTag(.{ .movzx = .{ .src = src, .dst = dst } });
    }

    pub fn unary(self: *Self, ty: Type, operator: UnaryOp, operand: Operand) Error!void {
        try self.addTag(.{ .unary = .{ .ty = ty, .operator = operator, .operand = operand } });
    }

    pub fn binary(self: *Self, ty: Type, operator: BinOp, src: Operand, dst: Operand) Error!void {
        try self.addTag(.{ .binary = .{ .ty = ty, .operator = operator, .src = src, .dst = dst } });
    }

    pub fn xor(self: *Self, ty: Type, src: Operand, dst: Operand) Error!void {
        try self.addTag(.{ .binary = .{ .ty = ty, .operator = .bit_xor, .src = src, .dst = dst } });
    }

    pub fn zeroOut(self: *Self, ty: Type, operand: Operand) Error!void {
        try self.addTag(.{ .zero_out = .{ .ty = ty, .operand = operand } });
    }

    pub fn cmp(self: *Self, ty: Type, lhs: Operand, rhs: Operand) Error!void {
        try self.addTag(.{ .cmp = .{ .ty = ty, .lhs = lhs, .rhs = rhs } });
    }

    pub fn idiv(self: *Self, ty: Type, operand: Operand) Error!void {
        try self.addTag(.{ .idiv = .{ .ty = ty, .operand = operand } });
    }

    pub fn div(self: *Self, ty: Type, operand: Operand) Error!void {
        try self.addTag(.{ .div = .{ .ty = ty, .operand = operand } });
    }

    pub fn cdq(self: *Self, ty: Type) Error!void {
        try self.addTag(.{ .cdq = ty });
    }

    pub fn label(self: *Self, name: lib.Identifier) Error!void {
        try self.addTag(.{ .label = name });
    }

    pub fn jump(self: *Self, target: lib.Identifier) Error!void {
        try self.addTag(.{ .jump = target });
    }

    pub fn jumpCC(self: *Self, cc: CondCode, target: lib.Identifier) Error!void {
        try self.addTag(.{ .jump_cc = .{ .cc = cc, .target = target } });
    }

    pub fn setCC(self: *Self, cc: CondCode, operand: Operand) Error!void {
        try self.addTag(.{ .set_cc = .{ .cc = cc, .operand = operand } });
    }

    pub fn push(self: *Self, operand: Operand) Error!void {
        try self.addTag(.{ .push = operand });
    }

    pub fn call(self: *Self, name: lib.Identifier) Error!void {
        try self.addTag(.{ .call = name });
    }

    pub fn comment(self: *Self, text: []const u8) Error!void {
        try self.addTag(.{ .comment = text });
    }

    pub fn convert(self: *Self, src: Operand, src_ty: Type, dst: Operand, dst_ty: Type) Error!void {
        try self.addTag(.{ .convert = .{ .src = src, .src_ty = src_ty, .dst = dst, .dst_ty = dst_ty } });
    }

    pub fn ret(self: *Self) Error!void {
        try self.addTag(.ret);
    }

    pub fn allocateStack(self: *Self, bytes: usize) Error!void {
        try self.addTag(.{ .binary = .{
            .ty = .quadword,
            .operator = .sub,
            .src = .{ .imm = @intCast(bytes) },
            .dst = .{ .reg = .stack_pointer },
        } });
    }

    pub fn deallocateStack(self: *Self, bytes: usize) Error!void {
        try self.addTag(.{ .binary = .{
            .ty = .quadword,
            .operator = .add,
            .src = .{ .imm = @intCast(bytes) },
            .dst = .{ .reg = .stack_pointer },
        } });
    }

    pub fn zero(self: *Self, ty: Type) Error!Operand {
        return switch (ty) {
            .longword, .quadword => .{ .imm = 0 },
            .single, .double => self.constantOperand(.{ .double = 0.0 }, 8, "zero"),
        };
    }

    pub fn constantOperand(self: *Self, constant: lib.Constant, alignment: usize, name_str: []const u8) Error!Operand {
        if (self.constants.getPtr(constant)) |c| {
            c.alignment = @max(c.alignment, alignment);
            return .{ .constant = c.name };
        }

        const name = blk: {
            const ident = try self.state.identifiers.random(name_str);
            try self.constants.put(constant, .{
                .init = lib.symbols.StaticInit.fromConstant(constant),
                .name = ident,
                .alignment = alignment,
            });
            break :blk ident;
        };

        return .{ .constant = name };
    }

    pub fn newLabel(self: *Self, name: []const u8) Error!lib.Identifier {
        return self.state.identifiers.random(name);
    }

    pub fn lowerValue(self: *Self, value: lib.tacky.Value) Error!Operand {
        return switch (value) {
            .constant => |constant| switch (constant) {
                .int => |n| .{ .imm = n },
                .uint => |n| .{ .imm = n },
                .long => |n| .{ .imm = n },
                .ulong => |n| .{ .imm = @bitCast(n) },
                .float, .double => self.constantOperand(constant, 8, "float_literal"),
            },
            .variable => |name| .{ .pseudo = name },
        };
    }

    pub fn valueType(self: *const Self, value: lib.tacky.Value) Type {
        return value.ty(&self.state.symbols).toAsmType();
    }
};
