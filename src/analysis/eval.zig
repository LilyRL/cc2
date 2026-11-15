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
                .negate => negate(operand) orelse {
                    try diagnostics.addMessage(.consteval, "cannot negate an unsigned integer", expr.span);
                    return Error.Invalid;
                },
                .not => not(operand) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply logical not to a non-integer", expr.span);
                    return Error.Invalid;
                },
                .bitwise_not => bitwise_not(operand) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply bitwise not to a non-integer", expr.span);
                    return Error.Invalid;
                },
            };
        },
        .binary => |b| {
            const left = try eval(b.lhs, diagnostics);
            const right = try eval(b.rhs, diagnostics);
            // FIXME: i dont think this should happen when it is a shift
            const lhs, const rhs = left.toCommonPair(right);
            return switch (b.op) {
                .add => add(lhs, rhs),
                .sub => sub(lhs, rhs),
                .mul => mul(lhs, rhs),
                .div => div(lhs, rhs) orelse {
                    try diagnostics.addMessage(.consteval, "cannot divide by zero", expr.span);
                    return Error.Invalid;
                },
                .rem => rem(lhs, rhs) catch |e| {
                    const message: []const u8 = switch (e) {
                        error.ByZero => "cannot divide by zero",
                        error.NonInt => "cannot apply remainder operator to a non-integer",
                    };
                    try diagnostics.addMessage(.consteval, message, expr.span);
                    return Error.Invalid;
                },
                .@"and" => @"and"(lhs, rhs) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply logical and to a non-integer", expr.span);
                    return Error.Invalid;
                },
                .@"or" => @"or"(lhs, rhs) orelse {
                    try diagnostics.addMessage(.consteval, "cannot apply logical or to a non-integer", expr.span);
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
                .shl => shl(lhs, rhs) catch |e| {
                    const message = shiftErrorToString(e);
                    try diagnostics.addMessage(.consteval, message, expr.span);
                    return Error.Invalid;
                },
                .shr => shr(lhs, rhs) catch |e| {
                    const message = shiftErrorToString(e);
                    try diagnostics.addMessage(.consteval, message, expr.span);
                    return Error.Invalid;
                },
                .lt => lt(lhs, rhs),
                .le => le(lhs, rhs),
                .gt => gt(lhs, rhs),
                .ge => ge(lhs, rhs),
                .eq => eq(lhs, rhs),
                .ne => ne(lhs, rhs),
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
            if (condition.toInt() != 0) {
                return try eval(c.if_true, diagnostics);
            } else {
                return try eval(c.if_false, diagnostics);
            }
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

fn negate(constant: Constant) ?Constant {
    return switch (constant) {
        .int => |i| .{ .int = -i },
        .long => |l| .{ .long = -l },
        .float => |f| .{ .float = -f },
        .double => |d| .{ .double = -d },
        .uint, .ulong => null,
    };
}

fn bitwise_not(constant: Constant) ?Constant {
    return switch (constant) {
        .int => |i| .{ .int = ~i },
        .long => |l| .{ .long = ~l },
        .uint => |u| .{ .uint = ~u },
        .ulong => |ul| .{ .ulong = ~ul },
        .float, .double => return null,
    };
}

fn not(constant: Constant) ?Constant {
    return switch (constant) {
        .int => |i| .{ .int = if (i == 0) 1 else 0 },
        .long => |l| .{ .long = if (l == 0) 1 else 0 },
        .uint => |u| .{ .uint = if (u == 0) 1 else 0 },
        .ulong => |ul| .{ .ulong = if (ul == 0) 1 else 0 },
        .float, .double => return null,
    };
}

fn add(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i + rhs.int },
        .long => |l| .{ .long = l + rhs.long },
        .uint => |u| .{ .uint = u + rhs.uint },
        .ulong => |ul| .{ .ulong = ul + rhs.ulong },
        .float => |f| .{ .float = f + rhs.float },
        .double => |d| .{ .double = d + rhs.double },
    };
}

fn sub(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i - rhs.int },
        .long => |l| .{ .long = l - rhs.long },
        .uint => |u| .{ .uint = u - rhs.uint },
        .ulong => |ul| .{ .ulong = ul - rhs.ulong },
        .float => |f| .{ .float = f - rhs.float },
        .double => |d| .{ .double = d - rhs.double },
    };
}

fn mul(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i * rhs.int },
        .long => |l| .{ .long = l * rhs.long },
        .uint => |u| .{ .uint = u * rhs.uint },
        .ulong => |ul| .{ .ulong = ul * rhs.ulong },
        .float => |f| .{ .float = f * rhs.float },
        .double => |d| .{ .double = d * rhs.double },
    };
}

fn div(lhs: Constant, rhs: Constant) ?Constant {
    if (rhs.isZero()) {
        return null;
    }

    return switch (lhs) {
        .int => |i| .{ .int = @divTrunc(i, rhs.int) },
        .long => |l| .{ .long = @divTrunc(l, rhs.long) },
        .uint => |u| .{ .uint = @divTrunc(u, rhs.uint) },
        .ulong => |ul| .{ .ulong = @divTrunc(ul, rhs.ulong) },
        .float => |f| .{ .float = f / rhs.float },
        .double => |d| .{ .double = d / rhs.double },
    };
}

const RemError = error{
    ByZero,
    NonInt,
};
fn rem(lhs: Constant, rhs: Constant) RemError!Constant {
    if (rhs.isZero()) {
        return RemError.ByZero;
    }

    return switch (lhs) {
        .int => |i| .{ .int = @rem(i, rhs.int) },
        .long => |l| .{ .long = @rem(l, rhs.long) },
        .uint => |u| .{ .uint = u % rhs.uint },
        .ulong => |ul| .{ .ulong = ul % rhs.ulong },
        .float, .double => return RemError.NonInt,
    };
}

fn @"and"(lhs: Constant, rhs: Constant) ?Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i != 0 and rhs.int != 0) 1 else 0 },
        .long => |l| .{ .int = if (l != 0 and rhs.long != 0) 1 else 0 },
        .uint => |u| .{ .int = if (u != 0 and rhs.uint != 0) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul != 0 and rhs.ulong != 0) 1 else 0 },
        .float, .double => null,
    };
}

fn @"or"(lhs: Constant, rhs: Constant) ?Constant {
    return switch (lhs) {
        .int => |i| .{ .int = if (i != 0 or rhs.int != 0) 1 else 0 },
        .long => |l| .{ .int = if (l != 0 or rhs.long != 0) 1 else 0 },
        .uint => |u| .{ .int = if (u != 0 or rhs.uint != 0) 1 else 0 },
        .ulong => |ul| .{ .int = if (ul != 0 or rhs.ulong != 0) 1 else 0 },
        .float, .double => null,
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
        error.RhsTooLarge => "cannot shift by more than the bit width of the type",
        error.NonInt => "cannot apply shift to a non-integer",
    };
}

fn maxShift(lhs: Constant) ShiftError!i128 {
    return switch (lhs) {
        .int => 31,
        .long => 63,
        .uint => 31,
        .ulong => 63,
        .float, .double => return ShiftError.NonInt,
    };
}

fn shr(lhs: Constant, rhs: Constant) ShiftError!Constant {
    if (rhs.isNegative()) {
        return ShiftError.RhsNegative;
    }

    const max_shift = try maxShift(lhs);
    if (rhs.toInt() > max_shift) {
        return ShiftError.RhsTooLarge;
    }

    return switch (lhs) {
        .int => |i| .{ .int = i >> @intCast(rhs.int) },
        .long => |l| .{ .long = l >> @intCast(rhs.long) },
        .uint => |u| .{ .uint = u >> @intCast(rhs.uint) },
        .ulong => |ul| .{ .ulong = ul >> @intCast(rhs.ulong) },
        .float, .double => return ShiftError.NonInt,
    };
}

fn shl(lhs: Constant, rhs: Constant) ShiftError!Constant {
    if (rhs.isNegative()) {
        return ShiftError.RhsNegative;
    }

    const max_shift = try maxShift(lhs);
    if (rhs.toInt() > max_shift) {
        return ShiftError.RhsTooLarge;
    }

    return switch (lhs) {
        .int => |i| .{ .int = i << @intCast(rhs.int) },
        .long => |l| .{ .long = l << @intCast(rhs.long) },
        .uint => |u| .{ .uint = u << @intCast(rhs.uint) },
        .ulong => |ul| .{ .ulong = ul << @intCast(rhs.ulong) },
        .float, .double => return ShiftError.NonInt,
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
