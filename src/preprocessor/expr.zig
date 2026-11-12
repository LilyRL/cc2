const std = @import("std");
const lib = @import("../root.zig");

const Token = lib.Token;
const Span = lib.Span;

pub const Error = error{ Invalid, OutOfMemory };

pub const Value = union(enum) {
    signed: i64,
    unsigned: u64,

    pub fn truthy(self: Value) bool {
        return switch (self) {
            .signed => |v| v != 0,
            .unsigned => |v| v != 0,
        };
    }

    fn asUnsigned(self: Value) u64 {
        return switch (self) {
            .signed => |v| @bitCast(v),
            .unsigned => |v| v,
        };
    }

    fn asSigned(self: Value) i64 {
        return switch (self) {
            .signed => |v| v,
            .unsigned => |v| @bitCast(v),
        };
    }

    fn fromBool(b: bool) Value {
        return .{ .signed = @intFromBool(b) };
    }

    fn cast(self: Value, to: Type) Value {
        return switch (to) {
            .signed => .{ .signed = self.asSigned() },
            .unsigned => .{ .unsigned = self.asUnsigned() },
        };
    }
};

const Type = enum { signed, unsigned };

fn typeOf(expr: *const Expr) Type {
    return switch (expr.tag) {
        .value => |v| switch (v) {
            .signed => .signed,
            .unsigned => .unsigned,
        },

        .unary => |u| switch (u.op) {
            .logical_not => .signed,
            else => typeOf(u.operand),
        },

        .binary => |b| switch (b.op) {
            .@"and", .@"or", .eq, .ne, .lt, .le, .gt, .ge => .signed,
            .shl, .shr => typeOf(b.lhs),
            else => if (typeOf(b.lhs) == .unsigned or typeOf(b.rhs) == .unsigned)
                .unsigned
            else
                .signed,
        },

        .conditional => |c| if (typeOf(c.if_true) == .unsigned or typeOf(c.if_false) == .unsigned)
            .unsigned
        else
            .signed,
    };
}

const UnaryOp = enum {
    plus,
    minus,
    logical_not,
    bitwise_not,
};

const BinaryOp = enum {
    mul,
    div,
    rem,
    add,
    sub,
    shl,
    shr,
    lt,
    le,
    gt,
    ge,
    eq,
    ne,
    bit_and,
    bit_xor,
    bit_or,
    @"and",
    @"or",
};

///////////////////////////////////////////////////////////////////////////////
//                                  Parsing                                  //
///////////////////////////////////////////////////////////////////////////////

pub const Expr = struct {
    span: Span,
    tag: Tag,

    pub const Tag = union(enum) {
        value: Value,
        unary: struct { op: UnaryOp, expr: *Expr },
        binary: struct { op: BinaryOp, lhs: *Expr, rhs: *Expr },
        conditional: struct { cond: *Expr, if_true: *Expr, if_false: *Expr },
    };
};

pub const Parser = struct {
    tokens: lib.utils.TokenConsumer,
    arena: std.mem.Allocator,
    diagnostics: *lib.Diagnostics,
    fallback_span: Span,

    pub fn init(tokens: []const Token, state: *lib.State, fallback_span: Span) Parser {
        return .{
            .tokens = lib.utils.TokenConsumer.new(tokens, state.diagnostics, state.arena, .preprocess),
            .i = 0,
            .arena = state.arena,
            .diagnostics = &state.diagnostics,
            .fallback_span = fallback_span,
        };
    }

    pub fn parse(self: *Parser) Error!*Expr {
        if (self.tokens.tokens.len == 0) {
            try self.addDiagnostic("expected expression", self.fallback_span);
            return Error.Invalid;
        }

        const expr = try self.parseExpr();

        if (self.tokens.peek()) |tok| {
            try self.addDiagnostic("looks like extra junk after the expression", tok.span);
            return Error.Invalid;
        }

        return expr;
    }

    fn parseExpr(self: *Parser) Error!*Expr {
        return self.parseConditional();
    }

    fn parseConditional(self: *Parser) Error!*Expr {
        const cond = try self.parseBinary(2);

        if (self.tokens.consumeIfPresent(.question_mark)) {
            const if_true = try self.parseConditional();
            _ = try self.expect(.colon);
            const if_false = try self.parseConditional();

            return self.newExpr(
                .{ .conditional = .{
                    .cond = cond,
                    .if_true = if_true,
                    .if_false = if_false,
                } },
                cond.span.join(if_false.span),
            );
        } else {
            return cond;
        }
    }

    fn parseBinary(self: *Parser, min_precedence: u8) Error!*Expr {
        var lhs = try self.parseUnary();

        while (self.tokens.peek()) |tok| {
            const op = tokenToBinop(tok) orelse break;
            const precedence = binopPrecedence(op);
            if (precedence < min_precedence) break;

            _ = self.next();
            const rhs = try self.parseBinary(precedence + 1);

            lhs = try self.newExpr(
                .{ .binary = .{ .op = op, .lhs = lhs, .rhs = rhs } },
                lhs.span.join(rhs.span),
            );
        }

        return lhs;
    }

    fn parseUnary(self: *Parser) Error!*Expr {
        if (self.peek()) |tok| {
            const op: ?UnaryOp = switch (tok.tag) {
                .add => .plus,
                .hyphen => .minus,
                .bang => .logical_not,
                .tilde => .bitwise_not,
                else => null,
            };

            if (op) |unary_op| {
                _ = self.next();
                const operand = try self.parseUnary();
                return self.newExpr(
                    .{ .unary = .{ .op = unary_op, .operand = operand } },
                    tok.span.join(operand.span),
                );
            }
        }

        return self.parsePrimary();
    }

    fn parseAtom(self: *Parser) Error!*Expr {
        const tok = try self.tokens.nextOrError();

        switch (tok.tag) {
            .open_paren => {
                var inner = try self.parseExpr();
                _ = try self.tokens.consume(.close_paren);
                inner.span.start -= 1;
                inner.span.end -= 1;
                return inner;
            },
            .literal => |constant| {
                return self.newExpr(
                    .{ .value = try self.constantToValue(constant, tok.span) },
                    tok.span,
                );
            },
            .ident => {
                @panic("ident found in preprocessor expr parsing. should have been replaced before now.");
            },
            else => {
                return self.addError("expected integer constant or '('", tok.span);
            },
        }
    }

    fn constantToValue(self: *Parser, constant: lib.Constant, span: Span) Error!Value {
        return switch (constant) {
            .int => |v| .{ .signed = @as(i64, v) },
            .uint => |v| .{ .unsigned = @as(u64, v) },
            .long => |v| .{ .signed = v },
            .ulong => |v| .{ .unsigned = v },
            .float, .double => self.addDiagnostic(
                "floating-point literal is not allowed in #if",
                span,
            ),
        };
    }

    fn addDiagnostic(self: *Parser, message: []const u8, span: Span) Error!void {
        try self.diagnostics.addMessage(.preprocess, message, span);
    }

    fn newExpr(self: *Parser, tag: Expr.Tag, span: Span) Error!*Expr {
        const expr = try self.arena.create(Expr);
        expr.* = .{ .tag = tag, .span = span };
        return expr;
    }
};

fn binopPrecedence(op: BinaryOp) u8 {
    return switch (op) {
        .@"or" => 2,
        .@"and" => 3,
        .bit_or => 4,
        .bit_xor => 5,
        .bit_and => 6,
        .eq, .ne => 7,
        .lt, .le, .gt, .ge => 8,
        .shl, .shr => 9,
        .add, .sub => 10,
        .mul, .div, .rem => 11,
    };
}

fn tokenToBinop(token: Token) ?BinaryOp {
    return switch (token.tag) {
        .pipe_pipe => .@"or",
        .ampersand_ampersand => .@"and",
        .pipe => .bit_or,
        .caret => .bit_xor,
        .ampersand => .bit_and,
        .equal_equal => .eq,
        .bang_equal => .ne,
        .less_than => .lt,
        .less_equal => .le,
        .greater_than => .gt,
        .greater_equal => .ge,
        .lshift => .shl,
        .rshift => .shr,
        .add => .add,
        .hyphen => .sub,
        .asterisk => .mul,
        .slash => .div,
        .percent => .rem,
        else => null,
    };
}

///////////////////////////////////////////////////////////////////////////////
//                                 Evaluation                                //
///////////////////////////////////////////////////////////////////////////////

fn evaluate(expr: *const Expr, diagnostics: *lib.Diagnostics) Error!Value {
    return switch (expr.tag) {
        .value => |v| v,
        .unary => |u| evalUnary(u.op, try evaluate(u.expr, diagnostics)),
        .binary => |b| evalBinary(b.op, b.lhs, b.rhs, expr.span, diagnostics),
        .conditional => |c| {
            const cond = try evaluate(c.cond, diagnostics);
            const chosen = if (cond.truthy()) c.if_true else c.if_false;
            const value = try evaluate(chosen, diagnostics);
            return value.cast(typeOf(expr));
        },
    };
}

fn evalUnary(op: UnaryOp, value: Value) Value {
    return switch (op) {
        .plus => value,

        .minus => switch (value) {
            .signed => |v| .{ .signed = -%v },
            .unsigned => |v| .{ .unsigned = -%v },
        },

        .logical_not => Value.fromBool(!value.truthy()),

        .bitwise_not => switch (value) {
            .signed => |v| .{ .signed = ~v },
            .unsigned => |v| .{ .unsigned = ~v },
        },
    };
}

fn evalBinary(op: BinaryOp, lhs_expr: *Expr, rhs_expr: *Expr, span: Span, diagnostics: *lib.Diagnostics) Error!Value {
    switch (op) {
        .@"and" => {
            const lhs = try evaluate(lhs_expr, diagnostics);
            if (!lhs.truthy()) return Value.fromBool(false);
            const rhs = try evaluate(rhs_expr, diagnostics);
            return Value.fromBool(rhs.truthy());
        },
        .@"or" => {
            const lhs = try evaluate(lhs_expr, diagnostics);
            if (lhs.truthy()) return Value.fromBool(true);
            const rhs = try evaluate(rhs_expr, diagnostics);
            return Value.fromBool(rhs.truthy());
        },
        else => {},
    }

    const lhs = try evaluate(lhs_expr, diagnostics);
    const rhs = try evaluate(rhs_expr, diagnostics);

    return switch (op) {
        .add, .sub, .mul, .div, .rem => evalArithmetic(op, lhs, rhs, span, diagnostics),
        .shl, .shr => evalShift(op, lhs, rhs, span, diagnostics),
        .bit_and, .bit_xor, .bit_or => evalBitwise(op, lhs, rhs),
        .lt, .le, .gt, .ge, .eq, .ne => Value.fromBool(evalCompare(op, lhs, rhs)),
        .logical_and, .logical_or => unreachable,
    };
}

fn evalArithmetic(
    op: BinaryOp,
    lhs: Value,
    rhs: Value,
    span: Span,
    diagnostics: *lib.Diagnostics,
) Error!Value {
    if (lhs == .unsigned or rhs == .unsigned) {
        const a = lhs.asUnsigned();
        const b = rhs.asUnsigned();

        if ((op == .div or op == .rem) and b == 0)
            return diagnostics.addMessage(.preprocess, "division by zero", span);

        return .{ .unsigned = switch (op) {
            .add => a +% b,
            .sub => a -% b,
            .mul => a *% b,
            .div => a / b,
            .rem => a % b,
            else => unreachable,
        } };
    }

    const a = lhs.asSigned();
    const b = rhs.asSigned();

    if ((op == .div or op == .rem) and b == 0)
        return diagnostics.addMessage(.preprocess, "division by zero", span);

    if ((op == .div or op == .rem) and a == std.math.minInt(i64) and b == -1)
        return diagnostics.addMessage(.preprocess, "integer overflow", span);

    return .{ .signed = switch (op) {
        .add => a +% b,
        .sub => a -% b,
        .mul => a *% b,
        .div => @divTrunc(a, b),
        .rem => @rem(a, b),
        else => unreachable,
    } };
}

fn evalBitwise(op: BinaryOp, lhs: Value, rhs: Value) Value {
    if (lhs == .unsigned or rhs == .unsigned) {
        const a = lhs.asUnsigned();
        const b = rhs.asUnsigned();
        return .{ .unsigned = switch (op) {
            .bit_and => a & b,
            .bit_xor => a ^ b,
            .bit_or => a | b,
            else => unreachable,
        } };
    }

    const a = lhs.asSigned();
    const b = rhs.asSigned();
    return .{ .signed = switch (op) {
        .bit_and => a & b,
        .bit_xor => a ^ b,
        .bit_or => a | b,
        else => unreachable,
    } };
}

fn evalCompare(op: BinaryOp, lhs: Value, rhs: Value) bool {
    if (lhs == .unsigned or rhs == .unsigned) {
        const a = lhs.asUnsigned();
        const b = rhs.asUnsigned();
        return switch (op) {
            .eq => a == b,
            .ne => a != b,
            .lt => a < b,
            .le => a <= b,
            .gt => a > b,
            .ge => a >= b,
            else => unreachable,
        };
    }

    const a = lhs.asSigned();
    const b = rhs.asSigned();
    return switch (op) {
        .eq => a == b,
        .ne => a != b,
        .lt => a < b,
        .le => a <= b,
        .gt => a > b,
        .ge => a >= b,
        else => unreachable,
    };
}

fn evalShift(
    op: BinaryOp,
    lhs: Value,
    rhs: Value,
    span: Span,
    diagnostics: *lib.Diagnostics,
) Error!Value {
    const count_u64: u64 = switch (rhs) {
        .signed => |v| if (v < 0)
            return diagnostics.addMessage(.preprocess, "negative shift count", span)
        else
            @intCast(v),
        .unsigned => |v| v,
    };

    if (count_u64 >= 64)
        return diagnostics.addMessage(.preprocess, "shift count out of range", span);

    const count: u6 = @intCast(count_u64);

    return switch (lhs) {
        .unsigned => |v| .{ .unsigned = switch (op) {
            .shl => v << count,
            .shr => v >> count,
            else => unreachable,
        } },
        .signed => |v| .{
            .signed = switch (op) {
                .shl => @bitCast(@as(u64, @bitCast(v)) << count),
                .shr => v >> count,
                else => unreachable,
            },
        },
    };
}
