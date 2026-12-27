const lib = @import("../root.zig");
const std = @import("std");
const tacky = lib.tacky;
const Constant = lib.Constant;
const StaticInit = lib.symbols.StaticInit;

pub const Error = error{ Invalid, OutOfMemory };

pub const Mode = enum {
    initializer,
};

pub const Environment = struct {
    variables: lib.Identifier.HashMap(StaticInit),
    diagnostics: *lib.Diagnostics,
    arena: std.mem.Allocator,
    functions: lib.Identifier.HashMap(tacky.Function),
    state: *lib.State,

    mode: Mode,
    i: usize,
    instructions: []const tacky.Instruction,
    label_map: lib.Identifier.HashMap(usize),

    pub fn new(state: *lib.State) Environment {
        return .{
            .variables = lib.Identifier.HashMap(StaticInit).init(state.gpa),
            .diagnostics = &state.diagnostics,
            .arena = state.arena,
            .functions = lib.Identifier.HashMap(tacky.Function).init(state.gpa),
            .state = state,
            .mode = .initializer,
            .i = 0,
            .instructions = &.{},
            .label_map = lib.Identifier.HashMap(usize).init(state.gpa),
        };
    }

    pub fn deinit(self: *Environment) void {
        self.variables.deinit();
        self.functions.deinit();
        self.label_map.deinit();
    }

    pub fn loadAndClearRegisters(self: *Environment, instructions: []const tacky.Instruction) lib.AllocError!void {
        try self.load(instructions);
        self.variables.clearRetainingCapacity();
    }

    pub fn load(self: *Environment, instructions: []const tacky.Instruction) lib.AllocError!void {
        self.instructions = instructions;
        self.label_map.clearRetainingCapacity();
        self.i = 0;

        for (instructions, 0..) |instruction, i| {
            switch (instruction.tag) {
                .label => |name| try self.label_map.put(name, i),
                else => {},
            }
        }
    }

    pub fn run(self: *Environment) Error!?StaticInit {
        while (self.i < self.instructions.len) : (self.i += 1) {
            if (try self.runInstruction(self.instructions[self.i])) |return_value| {
                return return_value;
            }
        }

        return null;
    }

    pub fn runAs(self: *Environment, mode: Mode) Error!?StaticInit {
        self.mode = mode;
        return self.run();
    }

    fn runInstruction(self: *Environment, instruction: tacky.Instruction) Error!?StaticInit {
        std.debug.assert(self.mode == .initializer);

        const span = instruction.span;
        switch (instruction.tag) {
            .ret => |value| return self.getValue(value),
            .unary => |u| try self.evalUnary(u, span),
            .binary => |b| try self.evalBinary(b, span),
            .copy => |c| {
                const dst = assertVariable(c.dst);
                const src = (try self.getValue(c.src)) orelse return null;
                try self.variables.put(dst, src);
            },
            .jmp => |to| self.jump(to),
            .jz => |jz| {
                const cond = (try self.getValue(jz.cond)) orelse return null;
                if (!truthy(cond)) {
                    self.jump(jz.target);
                }
            },
            .jnz => |jz| {
                const cond = (try self.getValue(jz.cond)) orelse return null;
                if (truthy(cond)) {
                    self.jump(jz.target);
                }
            },
            .call => |call| {
                const func = self.getFunction(call.name);
                var inner_environment = Environment.new(self.state);
                defer inner_environment.deinit();
                try inner_environment.load(func.body.items);

                for (call.args, func.params) |arg, param| {
                    const arg_value = (try self.getValue(arg)) orelse return null;
                    try inner_environment.variables.put(param.name, arg_value);
                }

                const maybe_result = try inner_environment.run();
                if (maybe_result) |res| {
                    const dst = assertVariable(call.dst);
                    try self.variables.put(dst, res);
                }
            },
            .sign_extend, .truncate, .zero_extend, .convert => |s| {
                const src = (try self.getValue(s.src)) orelse return null;
                const dst = assertVariable(s.dst);
                const output_type = self.state.symbols.get(dst).?.ty;
                try self.variables.put(dst, try self.convertValue(src, output_type, span));
            },
            .get_addr => |s| {
                const src = switch (s.src) {
                    .variable => |name| name,
                    .constant => return self.failNotConstant(span),
                };
                const symbol = self.state.symbols.get(src) orelse return self.failNotConstant(span);
                switch (symbol.attributes) {
                    .static => {},
                    else => return self.failNotConstant(span),
                }
                const dst = assertVariable(s.dst);
                try self.variables.put(dst, .{ .reference_to = .{ .base = src, .offset = 0 } });
            },
            .load, .store => return self.failNotConstant(span),
            .label, .comment => {},
        }

        return null;
    }

    fn getFunction(self: *Environment, name: lib.Identifier) tacky.Function {
        if (self.functions.get(name)) |func| {
            return func;
        } else {
            analysisError();
        }
    }

    fn jump(self: *Environment, to: lib.Identifier) void {
        if (self.label_map.get(to)) |i| {
            self.i = i;
        } else {
            analysisError();
        }
    }

    fn evalUnary(self: *Environment, u: tacky.Instruction.Unary, span: lib.Span) Error!void {
        const src = (try self.getValue(u.src)) orelse return;
        const dst = assertVariable(u.dst);
        const new_value: StaticInit = switch (u.op) {
            .not => .{ .int = if (truthy(src)) 0 else 1 },
            .bitwise_not, .negate => blk: {
                const constant = asConstant(src) orelse return self.failNotConstant(span);
                break :blk StaticInit.fromConstant(switch (u.op) {
                    .bitwise_not => bitwiseNot(constant),
                    .negate => negate(constant),
                    .not => unreachable,
                });
            },
        };

        try self.variables.put(dst, new_value);
    }

    fn evalBinary(self: *Environment, b: tacky.Instruction.Binary, span: lib.Span) Error!void {
        const lhs = (try self.getValue(b.lhs)) orelse return;
        const rhs = (try self.getValue(b.rhs)) orelse return;
        const dst = assertVariable(b.dst);
        const new_value: StaticInit = switch (b.op) {
            .add => try self.addValues(lhs, rhs, span),
            .sub => try self.subValues(lhs, rhs, span),
            else => blk: {
                const left = asConstant(lhs) orelse return self.failNotConstant(span);
                const right = asConstant(rhs) orelse return self.failNotConstant(span);
                const result: Constant = switch (b.op) {
                    .mul => mul(left, right),
                    .div => div(left, right) catch |e| {
                        const diagnostic = switch (e) {
                            error.ByZero => "attempted to compute division by 0",
                            error.Overflow => "attempted to compute division with overflow",
                        };
                        try self.addDiagnostic(diagnostic, span);
                        return Error.Invalid;
                    },
                    .mod => mod(left, right) catch |e| {
                        const diagnostic = switch (e) {
                            error.ByZero => "attempted to compute modulus by 0",
                            error.Overflow => "attempted to compute modulus with overflow",
                        };
                        try self.addDiagnostic(diagnostic, span);
                        return Error.Invalid;
                    },
                    .shl => shl(left, right) catch |e| {
                        const msg = shiftErrorToString(e);
                        try self.addDiagnostic(msg, span);
                        return Error.Invalid;
                    },
                    .shr => shr(left, right) catch |e| {
                        const msg = shiftErrorToString(e);
                        try self.addDiagnostic(msg, span);
                        return Error.Invalid;
                    },
                    .bit_and => bitAnd(left, right),
                    .bit_xor => bitXor(left, right),
                    .bit_or => bitOr(left, right),
                    .eq => eq(left, right),
                    .ne => ne(left, right),
                    .lt => lt(left, right),
                    .le => le(left, right),
                    .gt => gt(left, right),
                    .ge => ge(left, right),
                    .add, .sub => unreachable,
                };
                break :blk StaticInit.fromConstant(result);
            },
        };
        try self.variables.put(dst, new_value);
    }

    fn addValues(self: *Environment, lhs: StaticInit, rhs: StaticInit, span: lib.Span) Error!StaticInit {
        switch (lhs) {
            .reference_to => |ref| {
                const offset = integerOffset(rhs) orelse return self.failNotConstant(span);
                return .{ .reference_to = .{ .base = ref.base, .offset = ref.offset +% offset } };
            },
            else => switch (rhs) {
                .reference_to => |ref| {
                    const offset = integerOffset(lhs) orelse return self.failNotConstant(span);
                    return .{ .reference_to = .{ .base = ref.base, .offset = ref.offset +% offset } };
                },
                else => {
                    const left = asConstant(lhs) orelse return self.failNotConstant(span);
                    const right = asConstant(rhs) orelse return self.failNotConstant(span);
                    return StaticInit.fromConstant(add(left, right));
                },
            },
        }
    }

    fn subValues(self: *Environment, lhs: StaticInit, rhs: StaticInit, span: lib.Span) Error!StaticInit {
        switch (lhs) {
            .reference_to => |ref| {
                const offset = integerOffset(rhs) orelse return self.failNotConstant(span);
                return .{ .reference_to = .{ .base = ref.base, .offset = ref.offset -% offset } };
            },
            else => {
                const left = asConstant(lhs) orelse return self.failNotConstant(span);
                const right = asConstant(rhs) orelse return self.failNotConstant(span);
                return StaticInit.fromConstant(sub(left, right));
            },
        }
    }

    fn convertValue(self: *Environment, value: StaticInit, target_ty: lib.Type, span: lib.Span) Error!StaticInit {
        return switch (value) {
            .reference_to => switch (target_ty) {
                .pointer, .long, .ulong => value,
                else => self.failNotConstant(span),
            },
            else => StaticInit.fromConstant(value.toConstant().cast(target_ty.toConstantType())),
        };
    }

    fn getValue(self: *Environment, value: tacky.Value) Error!?StaticInit {
        switch (value) {
            .constant => |c| return StaticInit.fromConstant(c),
            .variable => |name| {
                if (self.variables.get(name)) |c| {
                    return c;
                } else {
                    switch (self.mode) {
                        .initializer => {
                            const name_str = name.str;
                            const msg = try self.arena.print("initializer element is not a constant expression ({s})", .{name_str});
                            const span = self.instructions[self.i].span;
                            try self.addDiagnostic(msg, span);
                            return Error.Invalid;
                        },
                    }
                }
            },
        }
    }

    fn assertVariable(value: tacky.Value) lib.Identifier {
        switch (value) {
            .variable => |name| return name,
            .constant => @panic("found a constant where a variable was expected"),
        }
    }

    fn addDiagnostic(self: *Environment, message: []const u8, span: lib.Span) lib.AllocError!void {
        return self.diagnostics.addMessage(.consteval, message, span);
    }

    fn failNotConstant(self: *Environment, span: lib.Span) Error {
        self.addDiagnostic("initializer element is not a constant expression", span) catch |err| return err;
        return Error.Invalid;
    }
};

fn asConstant(value: StaticInit) ?Constant {
    return switch (value) {
        .int, .uint, .long, .ulong, .float, .double => value.toConstant(),
        .reference_to => null,
    };
}

fn integerOffset(value: StaticInit) ?i32 {
    return switch (value) {
        .int, .uint, .long, .ulong => std.math.cast(i32, value.toConstant().toInt()),
        .float, .double, .reference_to => null,
    };
}

fn truthy(value: StaticInit) bool {
    return switch (value) {
        .reference_to => true,
        else => !value.isZero(),
    };
}

fn analysisError() noreturn {
    @panic("reached invalid code during consteval. this should have been caught during analysis");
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

fn bitwiseNot(constant: Constant) Constant {
    return switch (constant) {
        .int => |i| .{ .int = ~i },
        .uint => |u| .{ .uint = ~u },
        .long => |l| .{ .long = ~l },
        .ulong => |ul| .{ .ulong = ~ul },
        .float, .double => analysisError(),
    };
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

const ModError = error{
    ByZero,
    Overflow,
};

fn mod(lhs: Constant, rhs: Constant) ModError!Constant {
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
        .float, .double => analysisError(),
    };
}

fn bitAnd(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i & rhs.int },
        .long => |l| .{ .long = l & rhs.long },
        .uint => |u| .{ .uint = u & rhs.uint },
        .ulong => |ul| .{ .ulong = ul & rhs.ulong },
        .float, .double => analysisError(),
    };
}

fn bitXor(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i ^ rhs.int },
        .long => |l| .{ .long = l ^ rhs.long },
        .uint => |u| .{ .uint = u ^ rhs.uint },
        .ulong => |ul| .{ .ulong = ul ^ rhs.ulong },
        .float, .double => analysisError(),
    };
}

fn bitOr(lhs: Constant, rhs: Constant) Constant {
    return switch (lhs) {
        .int => |i| .{ .int = i | rhs.int },
        .long => |l| .{ .long = l | rhs.long },
        .uint => |u| .{ .uint = u | rhs.uint },
        .ulong => |ul| .{ .ulong = ul | rhs.ulong },
        .float, .double => analysisError(),
    };
}

const ShiftError = error{
    RhsNegative,
    RhsTooLarge,
};

fn shiftErrorToString(e: ShiftError) []const u8 {
    return switch (e) {
        error.RhsNegative => "cannot shift by a negative value",
        error.RhsTooLarge => "cannot shift by the width of the type or more",
    };
}

fn shiftWidth(lhs: Constant) ShiftError!u64 {
    return switch (lhs) {
        .int, .uint => 32,
        .long, .ulong => 64,
        .float, .double => analysisError(),
    };
}

fn shiftCount(rhs: Constant) ShiftError!u64 {
    return switch (rhs) {
        .int => |i| if (i < 0) ShiftError.RhsNegative else @intCast(i),
        .uint => |u| u,
        .long => |l| if (l < 0) ShiftError.RhsNegative else @intCast(l),
        .ulong => |ul| ul,
        .float, .double => analysisError(),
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
