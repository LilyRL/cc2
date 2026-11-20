const lib = @import("../root.zig");
const std = @import("std");

const Constant = lib.Constant;
const Expr = lib.ast.Expr;
const Error = lib.analysis.Error;

pub fn eval(expr: *Expr, diagnostics: *lib.Diagnostics) Error!Constant {
    switch (expr.tag) {
        .literal => |c| return c,
        .unary => |u| {
            const operand = try eval(u.expr, diagnostics);
            return switch (u.op) {
                .negate => negate(operand),
                .not => not(operand),
                .bitwise_not => bitwise_not(operand) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply bitwise not to a non-integer", expr.span);
                    return Error.Invalid;
                },
            };
        },
        // '0 : (1/0) : 1' and '1 || (1/0)' are valid according to the C standard, so we do have to short circuit
        // even though none of the supported operations obviously have side effects
        .binary => |b| {
            switch (b.op) {
                .@"and" => {
                    const left = try eval(b.lhs, diagnostics);
                    if (!truthy(left)) return .{ .int = 0 };
                    const right = try eval(b.rhs, diagnostics);
                    return .{ .int = if (truthy(right)) 1 else 0 };
                },
                .@"or" => {
                    const left = try eval(b.lhs, diagnostics);
                    if (truthy(left)) return .{ .int = 1 };
                    const right = try eval(b.rhs, diagnostics);
                    return .{ .int = if (truthy(right)) 1 else 0 };
                },
                else => {},
            }

            const left = try eval(b.lhs, diagnostics);
            const right = try eval(b.rhs, diagnostics);

            switch (b.op) {
                .shl => return shl(left, right) catch |e| {
                    try diagnostics.addMessage(.consteval, shiftErrorToString(e), expr.span);
                    return Error.Invalid;
                },
                .shr => return shr(left, right) catch |e| {
                    try diagnostics.addMessage(.consteval, shiftErrorToString(e), expr.span);
                    return Error.Invalid;
                },
                else => {},
            }

            const lhs, const rhs = left.toCommonPair(right);
            return switch (b.op) {
                .add => add(lhs, rhs),
                .sub => sub(lhs, rhs),
                .mul => mul(lhs, rhs),
                .div => div(lhs, rhs) catch |e| {
                    const message: []const u8 = switch (e) {
                        error.ByZero => "cannot divide by zero",
                        error.Overflow => "integer overflow in constant expression",
                    };
                    try diagnostics.addMessage(.consteval, message, expr.span);
                    return Error.Invalid;
                },
                .mod => rem(lhs, rhs) catch |e| {
                    const message: []const u8 = switch (e) {
                        error.ByZero => "cannot divide by zero",
                        error.NonInt => "cannot apply remainder operator to a non-integer",
                        error.Overflow => "integer overflow in constant expression",
                    };
                    try diagnostics.addMessage(.consteval, message, expr.span);
                    return Error.Invalid;
                },
                .bit_and => bit_and(lhs, rhs) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply bitwise and to a non-integer", expr.span);
                    return Error.Invalid;
                },
                .bit_xor => bit_xor(lhs, rhs) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply bitwise xor to a non-integer", expr.span);
                    return Error.Invalid;
                },
                .bit_or => bit_or(lhs, rhs) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply bitwise or to a non-integer", expr.span);
                    return Error.Invalid;
                },
                .lt => lt(lhs, rhs),
                .le => le(lhs, rhs),
                .gt => gt(lhs, rhs),
                .ge => ge(lhs, rhs),
                .eq => eq(lhs, rhs),
                .ne => ne(lhs, rhs),
                .@"and", .@"or", .shl, .shr => unreachable,
                .assign,
                .add_assign,
                .sub_assign,
                .mul_assign,
                .div_assign,
                .rem_assign,
                .bit_and_assign,
                .bit_xor_assign,
                .bit_or_assign,
                .shl_assign,
                .shr_assign,
                => {
                    @panic("unreachable");
                },
            };
        },
        .cast => |c| {
            const value = try eval(c.expr, diagnostics);
            return value.cast(c.target_type.toConstantType());
        },
        .conditional => |c| {
            const condition = try eval(c.cond, diagnostics);
            // '0 : (1/0) : 1' is valid according to the C standard, so we do have to short circuit
            const chosen = if (truthy(condition)) c.if_true else c.if_false;
            const value = try eval(chosen, diagnostics);

            if (binaryType(c.if_true, c.if_false)) |ty| {
                return value.cast(ty);
            }
            return value;
        },
        .assignment => {
            try diagnostics.addMessage(.consteval, "cannot assign in a constant context", expr.span);
            return Error.Invalid;
        },
        .call => {
            try diagnostics.addMessage(.consteval, "cannot call functions in a constant context", expr.span);
            return Error.Invalid;
        },
        .prefix => {
            try diagnostics.addMessage(.consteval, "cannot use prefix expressions in a constant context", expr.span);
            return Error.Invalid;
        },
        .postfix => {
            try diagnostics.addMessage(.consteval, "cannot use postfix expressions in a constant context", expr.span);
            return Error.Invalid;
        },
        .variable => {
            try diagnostics.addMessage(.consteval, "cannot use variables in a constant context", expr.span);
            return Error.Invalid;
        },
    }
}

fn truthy(constant: Constant) bool {
    return !constant.isZero();
}

fn exprType(expr: *const Expr) ?Constant.Type {
    return switch (expr.tag) {
        .literal => |c| c.ty().toConstantType(),
        .cast => |c| switch (c.target_type) {
            .function => null,
            else => c.target_type.toConstantType(),
        },
        .unary => |u| switch (u.op) {
            .not => .int,
            .negate, .bitwise_not => exprType(u.expr),
        },
        .binary => |b| switch (b.op) {
            .@"and", .@"or", .eq, .ne, .lt, .le, .gt, .ge => .int,
            .shl, .shr => exprType(b.lhs),
            .add, .sub, .mul, .div, .mod, .bit_and, .bit_xor, .bit_or => binaryType(b.lhs, b.rhs),
            .assign,
            .add_assign,
            .sub_assign,
            .mul_assign,
            .div_assign,
            .rem_assign,
            .bit_and_assign,
            .bit_xor_assign,
            .bit_or_assign,
            .shl_assign,
            .shr_assign,
            => null,
        },
        .conditional => |c| binaryType(c.if_true, c.if_false),
        .assignment, .call, .prefix, .postfix, .variable => null,
    };
}

fn binaryType(lhs: *const Expr, rhs: *const Expr) ?Constant.Type {
    const lhs_ty = exprType(lhs) orelse return null;
    const rhs_ty = exprType(rhs) orelse return null;
    return lhs_ty.commonType(rhs_ty);
}

fn negate(constant: Constant) Constant {
    return switch (constant) {
        .int => |i| .{ .int = -%i },
        .uint => |u| .{ .uint = 0 -% u },
        .long => |l| .{ .long = -%l },
        .ulong => |ul| .{ .ulong = 0 -% ul },
        .float => |f| .{ .float = -f },
        .double => |d| .{ .double = -d },
    };
}

fn bitwise_not(constant: Constant) ?Constant {
    return switch (constant) {
        .int => |i| .{ .int = ~i },
        .uint => |u| .{ .uint = ~u },
        .long => |l| .{ .long = ~l },
        .ulong => |ul| .{ .ulong = ~ul },
        .float, .double => null,
    };
}

fn not(constant: Constant) Constant {
    return .{ .int = if (truthy(constant)) 0 else 1 };
}

fn add(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i +% rhs.int },
        .uint => |u| .{ .uint = u +% rhs.uint },
        .long => |l| .{ .long = l +% rhs.long },
        .ulong => |ul| .{ .ulong = ul +% rhs.ulong },
        .float => |f| .{ .float = f + rhs.float },
        .double => |d| .{ .double = d + rhs.double },
    };
}

fn sub(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i -% rhs.int },
        .uint => |u| .{ .uint = u -% rhs.uint },
        .long => |l| .{ .long = l -% rhs.long },
        .ulong => |ul| .{ .ulong = ul -% rhs.ulong },
        .float => |f| .{ .float = f - rhs.float },
        .double => |d| .{ .double = d - rhs.double },
    };
}

fn mul(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i *% rhs.int },
        .uint => |u| .{ .uint = u *% rhs.uint },
        .long => |l| .{ .long = l *% rhs.long },
        .ulong => |ul| .{ .ulong = ul *% rhs.ulong },
        .float => |f| .{ .float = f * rhs.float },
        .double => |d| .{ .double = d * rhs.double },
    };
}

const DivError = error{
    ByZero,
    Overflow,
};

fn div(lhs: Constant, rhs: Constant) DivError!Constant {
    return switch (lhs) {
        .int => |l| {
            const r = rhs.int;
            if (r == 0) return error.ByZero;
            if (l == std.math.minInt(i32) and r == -1) return error.Overflow;
            return .{ .int = @divTrunc(l, r) };
        },
        .uint => |l| {
            const r = rhs.uint;
            if (r == 0) return error.ByZero;
            return .{ .uint = @divTrunc(l, r) };
        },
        .long => |l| {
            const r = rhs.long;
            if (r == 0) return error.ByZero;
            if (l == std.math.minInt(i64) and r == -1) return error.Overflow;
            return .{ .long = @divTrunc(l, r) };
        },
        .ulong => |l| {
            const r = rhs.ulong;
            if (r == 0) return error.ByZero;
            return .{ .ulong = @divTrunc(l, r) };
        },
        // floating point division by zero is defined as either infinity or NaN
        .float => |l| .{ .float = l / rhs.float },
        .double => |l| .{ .double = l / rhs.double },
    };
}

const RemError = error{
    ByZero,
    NonInt,
    Overflow,
};

fn rem(lhs: Constant, rhs: Constant) RemError!Constant {
    return switch (lhs) {
        .int => |l| {
            const r = rhs.int;
            if (r == 0) return error.ByZero;
            if (l == std.math.minInt(i32) and r == -1) return error.Overflow;
            return .{ .int = @rem(l, r) };
        },
        .long => |l| {
            const r = rhs.long;
            if (r == 0) return error.ByZero;
            if (l == std.math.minInt(i64) and r == -1) return error.Overflow;
            return .{ .long = @rem(l, r) };
        },
        .uint => |l| {
            const r = rhs.uint;
            if (r == 0) return error.ByZero;
            return .{ .uint = l % r };
        },
        .ulong => |l| {
            const r = rhs.ulong;
            if (r == 0) return error.ByZero;
            return .{ .ulong = l % r };
        },
        .float, .double => error.NonInt,
    };
}

fn bit_and(lhs: Constant, rhs: Constant) ?Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i & rhs.int },
        .long => |l| .{ .long = l & rhs.long },
        .uint => |u| .{ .uint = u & rhs.uint },
        .ulong => |ul| .{ .ulong = ul & rhs.ulong },
        .float, .double => null,
    };
}

fn bit_xor(lhs: Constant, rhs: Constant) ?Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i ^ rhs.int },
        .long => |l| .{ .long = l ^ rhs.long },
        .uint => |u| .{ .uint = u ^ rhs.uint },
        .ulong => |ul| .{ .ulong = ul ^ rhs.ulong },
        .float, .double => null,
    };
}

fn bit_or(lhs: Constant, rhs: Constant) ?Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i | rhs.int },
        .long => |l| .{ .long = l | rhs.long },
        .uint => |u| .{ .uint = u | rhs.uint },
        .ulong => |ul| .{ .ulong = ul | rhs.ulong },
        .float, .double => null,
    };
}

const ShiftError = error{
    RhsNegative,
    RhsTooLarge,
    NonInt,
};

fn shiftErrorToString(e: ShiftError) []const u8 {
    return switch (e) {
        error.RhsNegative => "cannot shift by a negative value",
        error.RhsTooLarge => "cannot shift by the width of the type or more",
        error.NonInt => "cannot apply shift to a non-integer",
    };
}

fn shiftWidth(lhs: Constant) ShiftError!u64 {
    return switch (lhs) {
        .int, .uint => 32,
        .long, .ulong => 64,
        .float, .double => ShiftError.NonInt,
    };
}

fn shiftCount(rhs: Constant) ShiftError!u64 {
    return switch (rhs) {
        .int => |i| if (i < 0) ShiftError.RhsNegative else @intCast(i),
        .uint => |u| u,
        .long => |l| if (l < 0) ShiftError.RhsNegative else @intCast(l),
        .ulong => |ul| ul,
        .float, .double => ShiftError.NonInt,
    };
}

fn checkedShiftCount(lhs: Constant, rhs: Constant) ShiftError!u64 {
    const count = try shiftCount(rhs);
    const width = try shiftWidth(lhs);
    if (count >= width) return ShiftError.RhsTooLarge;
    return count;
}

fn shr(lhs: Constant, rhs: Constant) ShiftError!Constant {
    const count = try checkedShiftCount(lhs, rhs);

    return switch (lhs) {
        .int => |i| .{ .int = i >> @intCast(count) },
        .long => |l| .{ .long = l >> @intCast(count) },
        .uint => |u| .{ .uint = u >> @intCast(count) },
        .ulong => |ul| .{ .ulong = ul >> @intCast(count) },
        .float, .double => unreachable,
    };
}

fn shl(lhs: Constant, rhs: Constant) ShiftError!Constant {
    const count = try checkedShiftCount(lhs, rhs);

    return switch (lhs) {
        .int => |i| .{ .int = i << @intCast(count) },
        .uint => |u| .{ .uint = u << @intCast(count) },
        .long => |l| .{ .long = l << @intCast(count) },
        .ulong => |ul| .{ .ulong = ul << @intCast(count) },
        .float, .double => unreachable,
    };
}

fn lt(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i < rhs.int) 1 else 0 },
        .long => |l| .{ .int = if (l < rhs.long) 1 else 0 },
        .uint => |u| .{ .int = if (u < rhs.uint) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul < rhs.ulong) 1 else 0 },
        .float => |f| .{ .int = if (f < rhs.float) 1 else 0 },
        .double => |d| .{ .int = if (d < rhs.double) 1 else 0 },
    };
}

fn le(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i <= rhs.int) 1 else 0 },
        .long => |l| .{ .int = if (l <= rhs.long) 1 else 0 },
        .uint => |u| .{ .int = if (u <= rhs.uint) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul <= rhs.ulong) 1 else 0 },
        .float => |f| .{ .int = if (f <= rhs.float) 1 else 0 },
        .double => |d| .{ .int = if (d <= rhs.double) 1 else 0 },
    };
}

fn gt(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i > rhs.int) 1 else 0 },
        .long => |l| .{ .int = if (l > rhs.long) 1 else 0 },
        .uint => |u| .{ .int = if (u > rhs.uint) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul > rhs.ulong) 1 else 0 },
        .float => |f| .{ .int = if (f > rhs.float) 1 else 0 },
        .double => |d| .{ .int = if (d > rhs.double) 1 else 0 },
    };
}

fn ge(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i >= rhs.int) 1 else 0 },
        .long => |l| .{ .int = if (l >= rhs.long) 1 else 0 },
        .uint => |u| .{ .int = if (u >= rhs.uint) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul >= rhs.ulong) 1 else 0 },
        .float => |f| .{ .int = if (f >= rhs.float) 1 else 0 },
        .double => |d| .{ .int = if (d >= rhs.double) 1 else 0 },
    };
}

fn eq(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i == rhs.int) 1 else 0 },
        .long => |l| .{ .int = if (l == rhs.long) 1 else 0 },
        .uint => |u| .{ .int = if (u == rhs.uint) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul == rhs.ulong) 1 else 0 },
        .float => |f| .{ .int = if (f == rhs.float) 1 else 0 },
        .double => |d| .{ .int = if (d == rhs.double) 1 else 0 },
    };
}

fn ne(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i != rhs.int) 1 else 0 },
        .long => |l| .{ .int = if (l != rhs.long) 1 else 0 },
        .uint => |u| .{ .int = if (u != rhs.uint) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul != rhs.ulong) 1 else 0 },
        .float => |f| .{ .int = if (f != rhs.float) 1 else 0 },
        .double => |d| .{ .int = if (d != rhs.double) 1 else 0 },
    };
}
