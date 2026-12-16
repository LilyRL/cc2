const std = @import("std");
const lib = @import("../root.zig");
const tacky = lib.tacky;
const Constant = lib.Constant;

const Error = error{ Invalid, OutOfMemory };

pub const Mode = enum {
    strict,
    simplify,
    emulator,
    initializer,
};

pub const Environment = struct {
    variables: lib.Identifier.HashMap(Constant),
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
            .variables = lib.Identifier.HashMap(Constant).init(state.gpa),
            .diagnostics = &state.diagnostics,
            .arena = state.arena,
            .functions = lib.Identifier.HashMap(tacky.Function).init(state.gpa),
            .state = state,
            .mode = .emulator,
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

    pub fn run(self: *Environment) Error!?Constant {
        return self.runAs(.emulator);
    }

    pub fn runAs(self: *Environment, mode: Mode) Error!?Constant {
        self.mode = mode;
        while (self.i < self.instructions.len) : (self.i += 1) {
            if (try self.runInstruction(self.instructions[self.i])) |return_value| {
                return return_value;
            }
        }

        return null;
    }

    pub fn evalStrict(self: *Environment) Error!void {
        self.mode = .strict;
        while (self.i < self.instructions.len) : (self.i += 1) {
            if (try self.runInstruction(self.instructions[self.i])) |return_value| {
                return return_value;
            }
        }
    }

    fn runInstruction(self: *Environment, instruction: tacky.Instruction) Error!?Constant {
        const span = instruction.span;
        switch (instruction.tag) {
            .ret => |value| return self.getValue(value),
            .unary => |u| try self.evalUnary(u),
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
                if (self.mode == .emulator or self.mode == .initializer) {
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
                } else {
                    try self.addDiagnostic("function calls are not supported in this context", instruction.span);
                    return Error.Invalid;
                }
            },
            .sign_extend, .truncate, .zero_extend, .convert => |s| {
                const src = (try self.getValue(s.src)) orelse return null;
                const dst = assertVariable(s.dst);
                const output_type = self.state.symbols.get(dst).?.ty;
                try self.variables.put(dst, src.cast(output_type.toConstantType()));
            },
            .get_addr, .load, .store => {
                try self.addDiagnostic("pointer operations are not supported in constant expressions", instruction.span);
                return Error.Invalid;
            },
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

    fn evalUnary(self: *Environment, u: tacky.Instruction.Unary) Error!void {
        const src = (try self.getValue(u.src)) orelse return;
        const dst = assertVariable(u.dst);
        const new_value = switch (u.op) {
            .bitwise_not => bitwiseNot(src),
            .negate => negate(src),
            .not => logicalNot(src),
        };

        try self.variables.put(dst, new_value);
    }

    fn evalBinary(self: *Environment, b: tacky.Instruction.Binary, span: lib.Span) Error!void {
        const lhs = (try self.getValue(b.lhs)) orelse return;
        const rhs = (try self.getValue(b.rhs)) orelse return;
        const dst = assertVariable(b.dst);
        const new_value = switch (b.op) {
            .add => add(lhs, rhs),
            .sub => sub(lhs, rhs),
            .mul => mul(lhs, rhs),
            .div => div(lhs, rhs) catch |e| {
                const diagnostic = switch (e) {
                    error.ByZero => "attempted to compute division by 0",
                    error.Overflow => "attempted to compute division with overflow",
                };
                try self.addDiagnostic(diagnostic, span);
                return Error.Invalid;
            },
            .mod => mod(lhs, rhs) catch |e| {
                const diagnostic = switch (e) {
                    error.ByZero => "attempted to compute modulus by 0",
                    error.Overflow => "attempted to compute modulus with overflow",
                };
                try self.addDiagnostic(diagnostic, span);
                return Error.Invalid;
            },
            .shl => shl(lhs, rhs) catch |e| {
                const msg = shiftErrorToString(e);
                try self.addDiagnostic(msg, span);
                return Error.Invalid;
            },
            .shr => shr(lhs, rhs) catch |e| {
                const msg = shiftErrorToString(e);
                try self.addDiagnostic(msg, span);
                return Error.Invalid;
            },
            .bit_and => bitAnd(lhs, rhs),
            .bit_xor => bitXor(lhs, rhs),
            .bit_or => bitOr(lhs, rhs),
            .eq => eq(lhs, rhs),
            .ne => ne(lhs, rhs),
            .lt => lt(lhs, rhs),
            .le => le(lhs, rhs),
            .gt => gt(lhs, rhs),
            .ge => ge(lhs, rhs),
        };
        try self.variables.put(dst, new_value);
    }

    fn getValue(self: *Environment, value: tacky.Value) Error!?Constant {
        switch (value) {
            .constant => |c| return c,
            .variable => |name| {
                if (self.variables.get(name)) |c| {
                    return c;
                } else {
                    switch (self.mode) {
                        .emulator => analysisError(),
                        .simplify => return null,
                        .strict, .initializer => {
                            const name_str = name.str;
                            const msg = try self.arena.print("initializer element is not a compile-time constant ({s})", .{name_str});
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
};

fn truthy(constant: Constant) bool {
    return !constant.isZero();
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

fn logicalNot(constant: Constant) Constant {
    return .{ .int = if (truthy(constant)) 0 else 1 };
}

fn logicalAnd(lhs: Constant, rhs: Constant) Constant {
    return .{ .int = if (truthy(lhs) and truthy(rhs)) 1 else 0 };
}

fn logicalOr(lhs: Constant, rhs: Constant) Constant {
    return .{ .int = if (truthy(lhs) or truthy(rhs)) 1 else 0 };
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
