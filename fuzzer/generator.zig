const std = @import("std");
const lib = @import("cc2");
const Err = lib.AllocError;

pub fn randomProgram(arena: std.mem.Allocator, gpa: std.mem.Allocator, rng: std.Random) Err!?[]*Stmt {
    var variables = std.StringHashMap(Variable).init(gpa);
    defer variables.deinit();
    var identifier_counter: u32 = 0;
    const state = RandomState{
        .arena = arena,
        .rng = rng,
        .variables = &variables,
        .function_return_type = .int,
        .identifier_counter = &identifier_counter,
    };
    return randomBlock(state);
}

const RandomState = struct {
    rng: std.Random,
    arena: std.mem.Allocator,
    variables: *std.StringHashMap(Variable),
    function_return_type: Type,
    is_inside_breakable: bool = false,
    is_inside_continuable: bool = false,
    identifier_counter: *u32,

    fn createExpr(state: RandomState, expr: Expr) Err!*Expr {
        const expr_ptr = try state.arena.create(Expr);
        expr_ptr.* = expr;
        return expr_ptr;
    }

    fn createStmt(state: RandomState, stmt: Stmt) Err!*Stmt {
        const stmt_ptr = try state.arena.create(Stmt);
        stmt_ptr.* = stmt;
        return stmt_ptr;
    }

    fn randomIdent(state: RandomState) Err![]const u8 {
        const ident = try state.arena.print("var_{d}", .{state.identifier_counter.*});
        state.identifier_counter.* += 1;
        return ident;
    }

    fn choice(state: RandomState, T: type, choices: []const T) T {
        return choices[state.rng.uintLessThan(usize, choices.len)];
    }

    fn randomBool(state: RandomState) bool {
        return state.rng.uintAtMost(u8, 1) == 0;
    }

    fn createRandomVariable(state: RandomState, ty: Type) Err![]const u8 {
        const name = try state.randomIdent();
        try state.variables.put(name, .{ .mutable = true, .ty = ty });
        return name;
    }

    fn randomVariable(state: RandomState, ty: Type) ?std.StringHashMap(Variable).Entry {
        var iter = state.variables.iterator();
        while (iter.next()) |kv| {
            const variable = kv.value_ptr;
            if (variable.mutable and variable.ty.eql(ty)) {
                return kv;
            }
        }

        return null;
    }

    fn randomVariableExpr(state: RandomState, ty: Type) Err!?*Expr {
        const variable = state.randomVariable(ty) orelse return null;
        return try state.createExpr(.{ .variable = variable.key_ptr.* });
    }

    fn createInnerScope(state: RandomState) Err!RandomState {
        const variables = try state.arena.create(std.StringHashMap(Variable));
        variables.* = try state.variables.clone();
        return RandomState{
            .rng = state.rng,
            .variables = variables,
            .arena = state.arena,
            .function_return_type = state.function_return_type,
            .is_inside_breakable = state.is_inside_breakable,
            .is_inside_continuable = state.is_inside_continuable,
            .identifier_counter = state.identifier_counter,
        };
    }

    fn createLoopScope(state: RandomState) Err!RandomState {
        var scope = try state.createInnerScope();
        scope.is_inside_breakable = true;
        scope.is_inside_continuable = true;
        return scope;
    }

    fn createSwitchScope(state: RandomState) Err!RandomState {
        var scope = try state.createInnerScope();
        scope.is_inside_breakable = true;
        return scope;
    }

    fn deinit(state: RandomState) void {
        state.variables.deinit();
    }
};

const Variable = struct {
    mutable: bool,
    ty: Type,
};

pub const Constant = union(enum) {
    int: i32,
    long: i64,
    uint: u32,
    ulong: u64,
    float: f32,
    double: f64,

    fn open01(rng: std.Random) f64 {
        // f64 can represent integers up to 2^53-1 exactly
        // we generate a random int uniform over [0, 2^53),
        // then add 0.5 and divide by 2^53 so the result is (0, 1)
        const bits: u64 = rng.int(u64) >> 11;
        const divisor = comptime std.math.pow(f64, 2, 53);
        return (@as(f64, @floatFromInt(bits)) + 0.5) / divisor;
    }

    // generates a random number that is mostly small, sometimes medium, and sometimes very big
    fn biasedRandom(comptime T: type, rng: std.Random) T {
        const is_float = comptime switch (@typeInfo(T)) {
            .float => true,
            .int => false,
            else => @compileError("biasedRandom requires an int or float type"),
        };

        const max_val = if (is_float) std.math.floatMax(T) else std.math.maxInt(T);
        const max_f: f64 = if (is_float) @floatCast(max_val) else @floatFromInt(max_val);

        const a: f64 = 10.0;
        const beta_bulk: f64 = 0.5;
        const beta_tail: f64 = @min(1.0, @log(9.0) / @log(max_f / (2.0 * a)));

        const u = open01(rng);
        const use_tail = rng.float(f64) < 0.1;
        const beta = if (use_tail) beta_tail else beta_bulk;

        const log_mag = @log(a) + (@log(u) - @log(1.0 - u)) / beta;
        const log_max = @log(max_f);
        if (log_mag >= log_max) return max_val;

        if (is_float) {
            const x: T = @floatCast(@exp(log_mag));
            return @min(x, max_val); // prevents rounding to inf
        }

        const x = @exp(log_mag);
        if (!(x < max_f)) return max_val;
        const U = @Int(.unsigned, @typeInfo(T).int.bits);
        const mag: U = @intFromFloat(@floor(x));
        if (@typeInfo(T).int.signedness == .signed) {
            return @intCast(mag);
        }
        return mag;
    }

    fn random(ty: Type, rng: std.Random) Constant {
        return switch (ty) {
            .int => .{ .int = biasedRandom(i32, rng) },
            .long => .{ .long = biasedRandom(i64, rng) },
            .uint => .{ .uint = biasedRandom(u32, rng) },
            .ulong => .{ .ulong = biasedRandom(u64, rng) },
            .float => .{ .float = biasedRandom(f32, rng) },
            .double => .{ .double = biasedRandom(f64, rng) },
            else => unreachable,
        };
    }

    fn randomUintLessThan(rng: std.Random, max_value: u32) Constant {
        return .{ .uint = rng.uintLessThan(u32, max_value) };
    }
};

pub const Type = union(enum) {
    int,
    long,
    uint,
    ulong,
    float,
    double,
    ptr: *const Type,

    fn sizeBits(self: Type) u7 {
        return switch (self) {
            .int, .uint, .float => 32,
            .long, .ulong, .double, .ptr => 64,
        };
    }

    fn eql(a: Type, b: Type) bool {
        return switch (a) {
            .int => b == .int,
            .long => b == .long,
            .uint => b == .uint,
            .ulong => b == .ulong,
            .float => b == .float,
            .double => b == .double,
            .ptr => |a_inner| switch (b) {
                .ptr => |b_inner| a_inner.eql(b_inner.*),
                else => false,
            },
        };
    }

    fn randomNonPointer(rng: std.Random) Type {
        return switch (rng.int(u32) % 6) {
            0 => .int,
            1 => .long,
            2 => .uint,
            3 => .ulong,
            4 => .float,
            5 => .double,
            else => unreachable,
        };
    }

    fn randomInteger(rng: std.Random) Type {
        return switch (rng.uintLessThan(u8, 4)) {
            0 => .int,
            1 => .long,
            2 => .uint,
            3 => .ulong,
            else => unreachable,
        };
    }

    fn random(rng: std.Random, arena: std.mem.Allocator) Err!Type {
        var ty = randomNonPointer(rng);
        while (rng.uintLessThan(u8, 7) == 0) {
            const ptr_type = try arena.create(Type);
            ptr_type.* = ty;
            ty = .{ .ptr = ptr_type };
        }
        return ty;
    }
};

pub const Builtin = enum {
    isnan,
    isinf,

    const BuiltinTypes = struct {
        builtin: Builtin,
        args: []const []const Type,
    };

    const int_builtins = [_]BuiltinTypes{
        .{ .builtin = .isnan, .args = &.{ &.{.float}, &.{.double} } },
        .{ .builtin = .isinf, .args = &.{ &.{.float}, &.{.double} } },
    };

    const no_builtins = [_]BuiltinTypes{};

    pub fn name(self: Builtin) []const u8 {
        return @tagName(self);
    }

    fn builtinsReturningType(ty: Type) []const BuiltinTypes {
        return switch (ty) {
            .int => &int_builtins,
            else => &no_builtins,
        };
    }

    fn randomBuiltinReturningType(ty: Type, rng: std.Random) ?BuiltinTypes {
        const builtins = builtinsReturningType(ty);
        if (builtins.len == 0) {
            return null;
        } else {
            return builtins[rng.uintLessThan(usize, builtins.len)];
        }
    }
};

pub const Expr = union(enum) {
    const Tag = @typeInfo(Expr).@"union".tag_type.?;
    const max_depth = 8;
    const max_tries = 10;

    pub const Fix = struct {
        pub const Op = enum { inc, dec };
        pub const Position = enum { pre, post };

        op: Op,
        target: *Expr,
        pos: Position,
    };

    variable: []const u8,
    literal: Constant,
    cast: struct { expr: *Expr, target_type: Type },
    deref: *Expr,
    addr_of: *Expr,
    assign: struct { lvalue: *LValue, rvalue: *Expr },
    unary: struct { operand: *Expr, op: UnaryOperator },
    binary: struct { lhs: *Expr, rhs: *Expr, op: BinaryOperator },
    fix: Fix,
    conditional: struct { cond: *Expr, if_true: *Expr, if_false: *Expr },
    builtin: struct { builtin: Builtin, args: []*Expr },
    call: struct { name: []const u8, args: []*Expr },

    const side_effect_probabilities = Probabilities(Tag, &.{
        .{ .assign, 5 },
        .{ .fix, 1 },
    });

    const probabilities = Probabilities(Tag, &.{
        .{ .variable, 10 },
        .{ .literal, 10 },
        .{ .cast, 2 },
        .{ .deref, 2 },
        .{ .addr_of, 2 },
        .{ .unary, 5 },
        .{ .binary, 5 },
        .{ .conditional, 1 },
        .{ .builtin, 1 },
    });

    fn random(state: RandomState, ret: Type, depth: usize, side_effects: bool) Err!?*Expr {
        var tries: usize = 0;
        while (tries < max_tries) : (tries += 1) {
            const option = if (side_effects) side_effect_probabilities.choose(state.rng) else probabilities.choose(state.rng);

            if (depth >= max_depth) {
                switch (option) {
                    .variable, .literal, .addr_of => {},
                    else => continue,
                }
            }

            switch (option) {
                .variable => {
                    var iter = state.variables.iterator();
                    while (iter.next()) |kv| {
                        const variable = kv.value_ptr;
                        const name = kv.key_ptr.*;
                        if (variable.ty.eql(ret)) {
                            return state.createExpr(.{ .variable = name });
                        }
                    }
                },
                .literal => {
                    if (ret == .ptr) continue;
                    const literal = Constant.random(ret, state.rng);
                    return state.createExpr(.{ .literal = literal });
                },
                .cast => {
                    if (ret == .ptr) continue;
                    const other_type = Type.randomNonPointer(state.rng);
                    const expr = try Expr.random(state, other_type, depth + 1, false) orelse continue;
                    return state.createExpr(.{ .cast = .{ .expr = expr, .target_type = ret } });
                },
                .deref => {
                    const ptr_type = try state.arena.create(Type);
                    ptr_type.* = ret;
                    const expr = try Expr.random(state, .{ .ptr = ptr_type }, depth + 1, false) orelse continue;
                    return state.createExpr(.{ .deref = expr });
                },
                .addr_of => {
                    const inner_type = switch (ret) {
                        .ptr => |inner| inner.*,
                        else => continue,
                    };
                    const variable = try state.randomVariableExpr(inner_type) orelse continue;
                    return state.createExpr(.{ .addr_of = variable });
                },
                .assign => {
                    const lvalue = try LValue.random(state, ret) orelse continue;
                    const rvalue = try Expr.random(state, ret, depth + 1, false) orelse continue;
                    return state.createExpr(.{ .assign = .{ .lvalue = lvalue, .rvalue = rvalue } });
                },
                .unary => {
                    const op = UnaryOperator.randomOperatorThatReturnsType(ret, state.rng) orelse continue;
                    const operand = try Expr.random(state, ret, depth + 1, false) orelse continue;
                    return state.createExpr(.{ .unary = .{ .operand = operand, .op = op } });
                },
                .binary => {
                    const op_type = BinaryOperator.randomOperatorThatReturnsType(ret, state.rng) orelse continue;
                    const lhs_ty = state.choice(Type, op_type.lhs);
                    const rhs_ty = state.choice(Type, op_type.rhs);
                    const lhs = try Expr.random(state, lhs_ty, depth + 1, false) orelse continue;
                    const rhs = if (op_type.op.isShift())
                        try state.createExpr(.{ .literal = Constant.randomUintLessThan(state.rng, lhs_ty.sizeBits()) })
                    else
                        try Expr.random(state, rhs_ty, depth + 1, false) orelse continue;

                    const safe_rhs = if (op_type.op == .div or op_type.op == .mod) blk: {
                        const function_name = switch (rhs_ty) {
                            .int => "safe_int_denominator",
                            .long => "safe_long_denominator",
                            .uint => "safe_uint_denominator",
                            .ulong => "safe_ulong_denominator",
                            .float => "safe_float_denominator",
                            .double => "safe_double_denominator",
                            .ptr => unreachable,
                        };
                        const args = try state.arena.alloc(*Expr, 1);
                        args[0] = rhs;
                        break :blk try state.createExpr(.{ .call = .{ .name = function_name, .args = args } });
                    } else rhs;

                    return state.createExpr(.{ .binary = .{ .lhs = lhs, .rhs = safe_rhs, .op = op_type.op } });
                },
                .fix => {
                    const target = try state.randomVariableExpr(ret) orelse continue;
                    const op: Fix.Op = if (state.randomBool()) .inc else .dec;
                    const position: Fix.Position = if (state.randomBool()) .pre else .post;
                    return state.createExpr(.{ .fix = .{ .op = op, .target = target, .pos = position } });
                },
                .conditional => {
                    const cond = try Expr.random(state, .int, depth + 1, false) orelse continue;
                    const if_true = try Expr.random(state, ret, depth + 1, false) orelse continue;
                    const if_false = try Expr.random(state, ret, depth + 1, false) orelse continue;
                    return state.createExpr(.{ .conditional = .{ .cond = cond, .if_true = if_true, .if_false = if_false } });
                },
                .builtin => {
                    const builtin_type = Builtin.randomBuiltinReturningType(ret, state.rng) orelse continue;
                    const arguement_types = state.choice([]const Type, builtin_type.args);
                    var args = try state.arena.alloc(*Expr, arguement_types.len);
                    var all_args_valid = true;
                    for (arguement_types, 0..) |arg_type, i| {
                        args[i] = try Expr.random(state, arg_type, depth + 1, false) orelse {
                            all_args_valid = false;
                            break;
                        };
                    }
                    if (!all_args_valid) continue;
                    return state.createExpr(.{ .builtin = .{ .builtin = builtin_type.builtin, .args = args } });
                },
                .call => unreachable,
            }
        }

        return null;
    }

    const scalar_options = [_]Tag{ .variable, .literal, .cast, .deref, .addr_of, .assign, .unary, .binary, .fix, .conditional, .builtin };
    const ptr_options = [_]Tag{ .variable, .deref, .addr_of, .assign, .unary, .binary, .conditional, .builtin };

    fn exprOptions(ret: Type) []const Tag {
        return switch (ret) {
            .int, .long, .uint, .ulong, .float, .double => &scalar_options,
            .ptr => &ptr_options,
        };
    }
};

pub const LValue = union(enum) {
    const Tag = @typeInfo(LValue).@"union".tag_type.?;

    variable: []const u8,
    deref: *LValue,

    fn random(state: RandomState, ty: Type) Err!?*LValue {
        const options: []const Tag = &.{ .variable, .deref };
        const offset = state.rng.uintAtMost(usize, 1);

        for (0..2) |i| {
            const option = options[(offset + i) % options.len];
            switch (option) {
                .variable => {
                    var iter = state.variables.iterator();
                    while (iter.next()) |kv| {
                        const variable = kv.value_ptr;
                        const name = kv.key_ptr.*;
                        if (variable.mutable and variable.ty.eql(ty)) {
                            const ptr = try state.arena.create(LValue);
                            ptr.* = .{ .variable = name };
                            return ptr;
                        }
                    }
                },
                .deref => {
                    const inner_type = try state.arena.create(Type);
                    inner_type.* = ty;
                    const lvalue = try LValue.random(state, .{ .ptr = inner_type }) orelse return null;
                    const ptr = try state.arena.create(LValue);
                    ptr.* = .{ .deref = lvalue };
                    return ptr;
                },
            }
        }

        return null;
    }
};

pub const BinaryOperator = enum {
    add,
    sub,
    mul,
    div,
    mod,
    shl,
    shr,
    bit_and,
    bit_xor,
    bit_or,
    logical_and,
    logical_or,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,

    fn isShift(self: BinaryOperator) bool {
        return switch (self) {
            .shr, .shl => true,
            else => false,
        };
    }

    /// a list of the types you can use with this operator to give you the desired result type
    const OperatorTypes = struct {
        op: BinaryOperator,
        lhs: []const Type,
        rhs: []const Type,

        fn splat(op: BinaryOperator, ty: []const Type) OperatorTypes {
            return .{ .rhs = ty, .lhs = ty, .op = op };
        }
    };

    const arithmetic_types = [_]Type{ .int, .long, .uint, .ulong, .float, .double };
    const integer_types = [_]Type{ .int, .long, .uint, .ulong };
    const comparison_operands = [_]Type{ .int, .long, .uint, .ulong, .float, .double };

    const int_ops = [_]OperatorTypes{
        OperatorTypes.splat(.eq, &comparison_operands),
        OperatorTypes.splat(.ne, &comparison_operands),
        OperatorTypes.splat(.lt, &comparison_operands),
        OperatorTypes.splat(.le, &comparison_operands),
        OperatorTypes.splat(.gt, &comparison_operands),
        OperatorTypes.splat(.ge, &comparison_operands),
        OperatorTypes.splat(.logical_and, &arithmetic_types),
        OperatorTypes.splat(.logical_or, &arithmetic_types),

        OperatorTypes.splat(.add, &[_]Type{.int}),
        OperatorTypes.splat(.sub, &[_]Type{.int}),
        OperatorTypes.splat(.mul, &[_]Type{.int}),
        OperatorTypes.splat(.div, &[_]Type{.int}),
        OperatorTypes.splat(.mod, &[_]Type{.int}),
        OperatorTypes.splat(.bit_and, &[_]Type{.int}),
        OperatorTypes.splat(.bit_xor, &[_]Type{.int}),
        OperatorTypes.splat(.bit_or, &[_]Type{.int}),
        .{ .op = .shl, .lhs = &[_]Type{.int}, .rhs = &integer_types },
        .{ .op = .shr, .lhs = &[_]Type{.int}, .rhs = &integer_types },
    };
    const long_ops = [_]OperatorTypes{
        OperatorTypes.splat(.add, &[_]Type{.long}),
        OperatorTypes.splat(.sub, &[_]Type{.long}),
        OperatorTypes.splat(.mul, &[_]Type{.long}),
        OperatorTypes.splat(.div, &[_]Type{.long}),
        OperatorTypes.splat(.mod, &[_]Type{.long}),
        OperatorTypes.splat(.bit_and, &[_]Type{.long}),
        OperatorTypes.splat(.bit_xor, &[_]Type{.long}),
        OperatorTypes.splat(.bit_or, &[_]Type{.long}),
        .{ .op = .shl, .lhs = &[_]Type{.long}, .rhs = &integer_types },
        .{ .op = .shr, .lhs = &[_]Type{.long}, .rhs = &integer_types },
    };
    const uint_ops = [_]OperatorTypes{
        OperatorTypes.splat(.add, &[_]Type{.uint}),
        OperatorTypes.splat(.sub, &[_]Type{.uint}),
        OperatorTypes.splat(.mul, &[_]Type{.uint}),
        OperatorTypes.splat(.div, &[_]Type{.uint}),
        OperatorTypes.splat(.mod, &[_]Type{.uint}),
        OperatorTypes.splat(.bit_and, &[_]Type{.uint}),
        OperatorTypes.splat(.bit_xor, &[_]Type{.uint}),
        OperatorTypes.splat(.bit_or, &[_]Type{.uint}),
        .{ .op = .shl, .lhs = &[_]Type{.uint}, .rhs = &integer_types },
        .{ .op = .shr, .lhs = &[_]Type{.uint}, .rhs = &integer_types },
    };
    const ulong_ops = [_]OperatorTypes{
        OperatorTypes.splat(.add, &[_]Type{.ulong}),
        OperatorTypes.splat(.sub, &[_]Type{.ulong}),
        OperatorTypes.splat(.mul, &[_]Type{.ulong}),
        OperatorTypes.splat(.div, &[_]Type{.ulong}),
        OperatorTypes.splat(.mod, &[_]Type{.ulong}),
        OperatorTypes.splat(.bit_and, &[_]Type{.ulong}),
        OperatorTypes.splat(.bit_xor, &[_]Type{.ulong}),
        OperatorTypes.splat(.bit_or, &[_]Type{.ulong}),
        .{ .op = .shl, .lhs = &[_]Type{.ulong}, .rhs = &integer_types },
        .{ .op = .shr, .lhs = &[_]Type{.ulong}, .rhs = &integer_types },
    };
    const float_ops = [_]OperatorTypes{
        OperatorTypes.splat(.add, &[_]Type{.float}),
        OperatorTypes.splat(.sub, &[_]Type{.float}),
        OperatorTypes.splat(.mul, &[_]Type{.float}),
        OperatorTypes.splat(.div, &[_]Type{.float}),
    };
    const double_ops = [_]OperatorTypes{
        OperatorTypes.splat(.add, &[_]Type{.double}),
        OperatorTypes.splat(.sub, &[_]Type{.double}),
        OperatorTypes.splat(.mul, &[_]Type{.double}),
        OperatorTypes.splat(.div, &[_]Type{.double}),
    };
    const no_ops = [_]OperatorTypes{};

    fn operatorsThatReturnType(ret: Type) []const OperatorTypes {
        return switch (ret) {
            .int => &int_ops,
            .long => &long_ops,
            .uint => &uint_ops,
            .ulong => &ulong_ops,
            .float => &float_ops,
            .double => &double_ops,
            // we have not implemented pointer arithmetic yet...
            .ptr => &no_ops,
        };
    }

    fn randomOperatorThatReturnsType(ret: Type, rng: std.Random) ?OperatorTypes {
        const ops = operatorsThatReturnType(ret);
        if (ops.len == 0) {
            return null;
        }
        return ops[rng.uintLessThan(usize, ops.len)];
    }
};

pub const UnaryOperator = enum {
    neg,
    bit_not,
    logical_not,

    const arithmetic_types = [_]Type{ .int, .long, .uint, .ulong, .float, .double };
    const integer_types = [_]Type{ .int, .long, .uint, .ulong };

    const signed_int_ops = [_]UnaryOperator{ .neg, .bit_not, .logical_not };
    const unsigned_int_ops = [_]UnaryOperator{ .bit_not, .logical_not };
    const float_ops = [_]UnaryOperator{.neg};
    const no_ops = [_]UnaryOperator{};

    fn operatorsThatReturnType(ret: Type) []const UnaryOperator {
        return switch (ret) {
            .int, .long => &signed_int_ops,
            .uint, .ulong => &unsigned_int_ops,
            .float, .double => &float_ops,
            else => &no_ops,
        };
    }

    fn randomOperatorThatReturnsType(ret: Type, rng: std.Random) ?UnaryOperator {
        const ops = operatorsThatReturnType(ret);
        if (ops.len == 0) {
            return null;
        }
        return ops[rng.uintLessThan(usize, ops.len)];
    }
};

pub const Stmt = union(enum) {
    side_effects: *Expr,
    ret: *Expr,
    iff: struct { cond: *Expr, if_true: *Stmt, if_false: ?*Stmt },
    decl: struct { name: []const u8, value: *Expr, ty: Type },
    compound: []*Stmt,
    @"break",
    @"continue",
    do_while: While,
    @"while": While,
    @"for": struct {
        init: ForInit,
        cond: ?*Expr,
        post: ?*Expr,
        body: []*Stmt,
    },
    @"switch": struct {
        value: *Expr,
        cases: []SwitchCase,
        default: ?[]*Stmt,
    },

    const Tag = @typeInfo(Stmt).@"union".tag_type.?;
    pub const ForInit = union(enum) {
        expr: *Expr,
        decl: struct { name: []const u8, value: *Expr, ty: Type = .int },
    };
    pub const While = struct { cond: *Expr, body: *Stmt };
    pub const SwitchCase = struct {
        value: Constant,
        stmts: []*Stmt,
        @"break": bool,
    };

    const max_tries = 10;

    const probabilities = Probabilities(Tag, &.{
        .{ .side_effects, 20 },
        .{ .ret, 1 },
        .{ .iff, 5 },
        .{ .decl, 50 },
        .{ .compound, 1 },
        .{ .@"break", 10 },
        .{ .@"continue", 20 },
        .{ .do_while, 3 },
        .{ .@"while", 3 },
        .{ .@"for", 3 },
        .{ .@"switch", 1 },
    });

    fn random(state: RandomState) Err!?*Stmt {
        var tries: usize = 0;
        while (tries < max_tries) : (tries += 1) {
            const option = probabilities.choose(state.rng);

            switch (option) {
                .side_effects => {
                    const ty = try Type.random(state.rng, state.arena);
                    const expr = try Expr.random(state, ty, 0, true) orelse continue;
                    return state.createStmt(.{ .side_effects = expr });
                },
                .ret => {
                    const expr = try Expr.random(state, state.function_return_type, 0, false) orelse continue;
                    return state.createStmt(.{ .ret = expr });
                },
                .iff => {
                    const cond = try Expr.random(state, .int, 0, false) orelse continue;
                    const if_true = try randomBlockStmt(state) orelse continue;
                    const if_false = if (randomBool(state.rng))
                        try randomBlockStmt(state) orelse continue
                    else
                        null;
                    return state.createStmt(.{ .iff = .{ .cond = cond, .if_true = if_true, .if_false = if_false } });
                },
                .decl => {
                    const ty = try Type.random(state.rng, state.arena);
                    const value = try Expr.random(state, ty, 0, false) orelse continue;
                    const name = try state.createRandomVariable(ty);
                    return state.createStmt(.{ .decl = .{ .name = name, .ty = ty, .value = value } });
                },
                .compound => {
                    const block = try randomBlock(state) orelse continue;
                    return state.createStmt(.{ .compound = block });
                },
                .@"break" => {
                    if (!state.is_inside_breakable) continue;
                    return state.createStmt(.@"break");
                },
                .@"continue" => {
                    if (!state.is_inside_continuable) continue;
                    return state.createStmt(.@"continue");
                },
                .do_while => {
                    const scope = try state.createLoopScope();
                    defer scope.deinit();
                    const body = try randomBlockStmt(scope) orelse continue;
                    const cond = try Expr.random(scope, .int, 0, false) orelse continue;
                    return state.createStmt(.{ .do_while = .{ .cond = cond, .body = body } });
                },
                .@"while" => {
                    const scope = try state.createLoopScope();
                    defer scope.deinit();
                    const cond = try Expr.random(scope, .int, 0, false) orelse continue;
                    const body = try randomBlockStmt(scope) orelse continue;
                    return state.createStmt(.{ .@"while" = .{ .cond = cond, .body = body } });
                },
                .@"for" => {
                    const scope = try state.createLoopScope();
                    defer scope.deinit();
                    const init: ForInit = if (randomBool(state.rng)) blk: {
                        const ty = try Type.random(scope.rng, scope.arena);
                        const value = try Expr.random(scope, ty, 0, false) orelse continue;
                        const name = try scope.createRandomVariable(ty);
                        break :blk .{ .decl = .{ .name = name, .ty = ty, .value = value } };
                    } else .{ .expr = try Expr.random(scope, .int, 0, false) orelse continue };
                    const cond = if (randomBool(state.rng))
                        try Expr.random(scope, .int, 0, false) orelse continue
                    else
                        null;
                    const post = if (randomBool(state.rng))
                        try Expr.random(scope, .int, 0, false) orelse continue
                    else
                        null;
                    const body = try randomBlock(scope) orelse continue;
                    return state.createStmt(.{ .@"for" = .{
                        .init = init,
                        .cond = cond,
                        .post = post,
                        .body = body,
                    } });
                },
                .@"switch" => {
                    const switch_ty = Type.randomInteger(state.rng);
                    const value = try Expr.random(state, switch_ty, 0, false) orelse continue;
                    const scope = try state.createSwitchScope();
                    defer scope.deinit();

                    const cases_len = sampleExponential(usize, state.rng, 0.5) + 1;
                    const cases = try state.arena.alloc(SwitchCase, cases_len);
                    var worked = true;
                    for (cases, 0..) |*switch_case, i| {
                        var case_value: Constant = undefined;
                        var found_unique = false;
                        var constant_tries: usize = 0;
                        while (constant_tries < max_tries) : (constant_tries += 1) {
                            const candidate = Constant.random(switch_ty, state.rng);
                            var duplicate = false;
                            for (cases[0..i]) |previous| {
                                if (std.meta.eql(previous.value, candidate)) {
                                    duplicate = true;
                                    break;
                                }
                            }
                            if (!duplicate) {
                                case_value = candidate;
                                found_unique = true;
                                break;
                            }
                        }
                        if (!found_unique) {
                            worked = false;
                            break;
                        }

                        const stmts = try randomBlock(scope) orelse {
                            worked = false;
                            break;
                        };
                        switch_case.* = .{
                            .value = case_value,
                            .stmts = stmts,
                            .@"break" = randomBool(state.rng),
                        };
                    }
                    if (!worked) continue;

                    const default = if (randomBool(state.rng))
                        try randomBlock(scope) orelse continue
                    else
                        null;
                    return state.createStmt(.{ .@"switch" = .{
                        .value = value,
                        .cases = cases,
                        .default = default,
                    } });
                },
            }
        }

        return null;
    }
};

fn blockLength(rng: std.Random) usize {
    // we dont want an empty block, which would otherwise be fairly common
    return sampleExponential(usize, rng, 0.3) + 1;
}

fn randomBlock(state: RandomState) Err!?[]*Stmt {
    const len = blockLength(state.rng);
    const output = try state.arena.alloc(*Stmt, len);

    const inner_state = try state.createInnerScope();
    defer inner_state.deinit();

    for (0..len) |i| {
        const max_strikes: usize = 3;
        var strikes: usize = 0;

        while (strikes < max_strikes) : (strikes += 1) {
            const stmt = try Stmt.random(inner_state) orelse continue;
            output[i] = stmt;
            break;
        }

        // we are really stuck
        if (strikes == max_strikes) return null;
    }

    return output;
}

fn randomBlockStmt(state: RandomState) Err!?*Stmt {
    const block = try randomBlock(state) orelse return null;
    return try state.createStmt(.{ .compound = block });
}

fn Probabilities(Value: type, comptime values: []const struct { Value, usize }) type {
    const Entry = struct { Value, usize };

    const total_probability = blk: {
        var total: usize = 0;
        for (values) |v| total += v[1];
        break :blk total;
    };

    const sorted_values = blk: {
        var sorted: [values.len]Entry = undefined;
        std.mem.copyForwards(Entry, &sorted, values);
        std.mem.sort(Entry, &sorted, {}, struct {
            fn lessThan(_: void, a: Entry, b: Entry) bool {
                return a[1] > b[1];
            }
        }.lessThan);
        break :blk sorted;
    };

    return struct {
        const total: usize = total_probability;
        const entries: [values.len]Entry = sorted_values;

        fn choose(rng: std.Random) Value {
            std.debug.assert(total > 0);
            const n = rng.uintLessThan(usize, total);
            var cumulative: usize = 0;
            for (entries) |entry| {
                cumulative += entry[1];
                if (n < cumulative) return entry[0];
            }
            unreachable;
        }
    };
}

// with pdf: λe^(-λx) (x>=0)
// and cdf: 1 - e^(-λx) (x>= 0)
// viewable here: https://www.desmos.com/calculator/lmemnndilr
//
// this function has the fun side effect of having an infinitesimally small
// chance of causing undefined behaviour on integer overflow
fn sampleExponential(T: type, rng: std.Random, lambda: f64) T {
    std.debug.assert(lambda > 0 and std.math.isFinite(lambda));

    const u = rng.float(f64);
    const x = -std.math.log1p(-u) / lambda;

    return switch (@typeInfo(T)) {
        .float => @floatCast(x),
        .int => @intFromFloat(x),
        else => @compileError("T must be an int or float type"),
    };
}

fn randomBool(rng: std.Random) bool {
    return rng.uintAtMost(u8, 1) == 0;
}
