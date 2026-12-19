const lib = @import("root.zig");
const std = @import("std");

const Identifier = lib.Identifier;
const Constant = lib.Constant;
const Type = lib.types.Type;
const Span = lib.Span;
const StorageClass = lib.types.StorageClass;

pub const Program = struct {
    declarations: std.ArrayList(Declaration),
    builtin_instantiations: lib.Builtin.Store,

    const FuncIter = struct {
        program: *Program,
        remaining: []Declaration,

        pub fn next(self: *FuncIter) ?*FunctionDeclaration {
            while (self.remaining.len != 0) {
                switch (self.remaining[0]) {
                    .function => |*f| {
                        self.remaining = self.remaining[1..];
                        return f;
                    },
                    .variable => {
                        self.remaining = self.remaining[1..];
                    },
                }
            }

            return null;
        }
    };

    pub fn functionIter(self: *Program) FuncIter {
        return .{
            .program = self,
            .remaining = self.declarations.items,
        };
    }

    pub fn deinit(self: *Program) void {
        self.builtin_instantiations.deinit();
    }
};

pub const IncDec = enum { increment, decrement };
pub const CompoundBinaryOperator = enum {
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

    pub fn toBinary(self: CompoundBinaryOperator) BinaryOperator {
        return switch (self) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
            .div => .div,
            .mod => .mod,
            .shl => .shl,
            .shr => .shr,
            .bit_and => .bit_and,
            .bit_xor => .bit_xor,
            .bit_or => .bit_or,
        };
    }
};

pub const UnaryOperator = enum {
    bitwise_not,
    negate,
    not,

    pub fn isBitwise(self: UnaryOperator) bool {
        return switch (self) {
            .bitwise_not => true,
            else => false,
        };
    }

    pub fn name(self: UnaryOperator) []const u8 {
        return switch (self) {
            .bitwise_not => "bitwise_not",
            .negate => "negate",
            .not => "not",
        };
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
    @"and",
    @"or",
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    assign,

    pub fn supportsType(self: BinaryOperator, lhs: *Expr, rhs: *Expr) bool {
        return switch (self) {
            .add, .sub => (lhs.ty.isPointer() or lhs.ty.isArithmetic()) and rhs.ty.isArithmetic(),
            .mul, .div => lhs.ty.isArithmetic() and rhs.ty.isArithmetic(),
            .mod => lhs.ty.isArithmetic() and rhs.ty.isArithmetic() and !lhs.ty.isFloatingPoint() and !rhs.ty.isFloatingPoint(),
            .shl, .shr, .bit_and, .bit_or, .bit_xor => lhs.ty.isInteger() and rhs.ty.isInteger(),
            .@"and", .@"or" => lhs.ty.isArithmetic() and rhs.ty.isArithmetic(),
            .eq, .ne => {
                const can_be_compared_normally = (lhs.ty.isArithmetic() and rhs.ty.isArithmetic()) or lhs.ty.eql(rhs.ty);
                const is_comparison_to_null_ptr = if (lhs.ty.isPointer()) rhs.isEqToNullPointer() else if (rhs.ty.isPointer()) lhs.isEqToNullPointer() else false;
                return can_be_compared_normally or is_comparison_to_null_ptr;
            },
            .lt, .le, .gt, .ge => lhs.ty.isArithmetic() and rhs.ty.isArithmetic(), // TODO: chapter 15
            .assign => lhs.ty.isArithmetic() == rhs.ty.isArithmetic() and lhs.ty.isPointer() == rhs.ty.isPointer(),
        };
    }

    pub fn isBitwise(self: BinaryOperator) bool {
        return switch (self) {
            .shl, .shr, .bit_and, .bit_or, .bit_xor => true,
            else => false,
        };
    }

    pub fn isLogical(self: BinaryOperator) bool {
        return switch (self) {
            .@"and", .@"or" => true,
            else => false,
        };
    }

    pub fn isComparison(self: BinaryOperator) bool {
        return switch (self) {
            .eq, .ne, .lt, .le, .gt, .ge => true,
            else => false,
        };
    }

    pub fn isShift(self: BinaryOperator) bool {
        return switch (self) {
            .shl, .shr => true,
            else => false,
        };
    }

    pub fn name(self: BinaryOperator) []const u8 {
        return switch (self) {
            .add => "add",
            .sub => "sub",
            .mul => "mul",
            .div => "div",
            .mod => "rem",
            .shl => "shl",
            .shr => "shr",
            .bit_and => "bit_and",
            .bit_xor => "bit_xor",
            .bit_or => "bit_or",
            .@"and" => "and",
            .@"or" => "or",
            .eq => "eq",
            .ne => "ne",
            .lt => "lt",
            .le => "le",
            .gt => "gt",
            .ge => "ge",
            .assign => "assign",
        };
    }
};

pub const Expr = struct {
    tag: Tag,
    span: Span,
    ty: lib.Type,

    pub const Tag = union(enum) {
        const Fix = struct { op: IncDec, target: *Expr };

        variable: Identifier,
        literal: Constant,
        cast: struct { target_type: Type, expr: *Expr },
        deref: *Expr,
        addr_of: *Expr,
        unary: struct { op: UnaryOperator, expr: *Expr },
        binary: struct { op: BinaryOperator, lhs: *Expr, rhs: *Expr },
        assignment: struct { target: *Expr, value: *Expr },
        compound_assignment: struct { op: CompoundBinaryOperator, target: *Expr, value: *Expr },
        prefix: Fix,
        postfix: Fix,
        conditional: struct { cond: *Expr, if_true: *Expr, if_false: *Expr },
        call: struct { name: Identifier, args: []*Expr },
        builtin: struct { builtin: lib.Builtin, args: []*Expr },
    };

    pub fn clone(self: *const Expr, allocator: std.mem.Allocator) lib.AllocError!*Expr {
        const tag: Tag = switch (self.tag) {
            .variable => |v| .{ .variable = v },
            .literal => |c| .{ .literal = c },
            .cast => |c| .{ .cast = .{
                .target_type = c.target_type,
                .expr = try c.expr.clone(allocator),
            } },
            .deref => |e| .{ .deref = try e.clone(allocator) },
            .addr_of => |e| .{ .addr_of = try e.clone(allocator) },
            .unary => |u| .{ .unary = .{
                .op = u.op,
                .expr = try u.expr.clone(allocator),
            } },
            .binary => |b| .{ .binary = .{
                .op = b.op,
                .lhs = try b.lhs.clone(allocator),
                .rhs = try b.rhs.clone(allocator),
            } },
            .assignment => |a| .{ .assignment = .{
                .target = try a.target.clone(allocator),
                .value = try a.value.clone(allocator),
            } },
            .compound_assignment => |a| .{ .compound_assignment = .{
                .op = a.op,
                .target = try a.target.clone(allocator),
                .value = try a.value.clone(allocator),
            } },
            .prefix => |p| .{ .prefix = .{
                .op = p.op,
                .target = try p.target.clone(allocator),
            } },
            .postfix => |p| .{ .postfix = .{
                .op = p.op,
                .target = try p.target.clone(allocator),
            } },
            .conditional => |c| .{ .conditional = .{
                .cond = try c.cond.clone(allocator),
                .if_true = try c.if_true.clone(allocator),
                .if_false = try c.if_false.clone(allocator),
            } },
            .call => |c| .{ .call = .{
                .name = c.name,
                .args = try cloneSlice(c.args, allocator),
            } },
            .builtin => |b| .{ .builtin = .{
                .builtin = b.builtin,
                .args = try cloneSlice(b.args, allocator),
            } },
        };

        const cloned = try allocator.create(Expr);
        cloned.* = .{
            .tag = tag,
            .span = self.span,
            .ty = self.ty,
        };
        return cloned;
    }

    pub fn cloneSlice(exprs: []const *Expr, allocator: std.mem.Allocator) lib.AllocError![]*Expr {
        const cloned = try allocator.alloc(*Expr, exprs.len);
        for (exprs, 0..) |expr, i| {
            cloned[i] = try expr.clone(allocator);
        }
        return cloned;
    }

    /// true constants where Constant.isNullPtr() == true
    pub fn isEqToNullPointer(self: *Expr) bool {
        return switch (self.tag) {
            .literal => |c| c.isEqToNullPtr(),
            else => false,
        };
    }

    pub fn commonType(a: *Expr, b: *Expr) ?lib.Type {
        if (a.ty.eql(b.ty)) {
            return a.ty;
        }

        if (a.ty.isPointer() or b.ty.isPointer()) {
            if (a.isEqToNullPointer()) {
                return b.ty;
            } else if (b.isEqToNullPointer()) {
                return a.ty;
            } else {
                return null;
            }
        } else {
            if (a.ty == .double or b.ty == .double) {
                return .double;
            } else if (a.ty == .float or b.ty == .float) {
                return .float;
            } else if (a.ty.sizeBytes() == b.ty.sizeBytes()) {
                return if (a.ty.isSignedInteger()) b.ty else a.ty;
            } else {
                return if (a.ty.sizeBytes() > b.ty.sizeBytes()) a.ty else b.ty;
            }
        }
    }

    pub fn canCastTo(self: *Expr, target_type: Type) bool {
        if (self.ty.eql(target_type)) return true;
        if (self.ty.isArithmetic() and target_type.isArithmetic()) return true;
        if (self.ty.isPointerOrInteger() and target_type.isPointerOrInteger()) return true;
        return false;
    }

    test "double can't cast to pointer" {
        const expr = .{ .tag = .{ .literal = .{ .tag = .{ .double = 1.0 } } }, .span = .dummy(), .ty = .double };
        try std.testing.expect(!expr.canCastTo(.pointer(.void)));
    }
};

pub const Block = []BlockItem;

pub const Declaration = union(enum) { function: FunctionDeclaration, variable: VariableDeclaration };

pub const FunctionParameter = struct {
    name: Identifier,
    span: Span,
    ty: Type,
};

pub const FunctionDeclaration = struct {
    name: Identifier,
    params: []FunctionParameter,
    body: ?Block,
    span: Span,
    name_span: Span,
    storage_class: StorageClass,
    return_type: Type,
};

pub const VariableDeclaration = struct {
    name: Identifier,
    init: ?*Expr,
    span: Span,
    storage_class: StorageClass,
    ty: Type,
};

pub const BlockItem = union(enum) {
    stmt: *Stmt,
    decl: Declaration,
};

pub const ForInit = union(enum) {
    decl: VariableDeclaration,
    expr: *Expr,
    none,
};

pub const Switch = struct {
    pub const CaseSet = std.HashMap(Constant, Span, CaseSetContext, 80);

    const CaseSetContext = struct {
        pub fn hash(_: CaseSetContext, constant: Constant) u64 {
            return switch (constant) {
                .int => |v| hashConstantValue(i32, .int, v),
                .uint => |v| hashConstantValue(u32, .uint, v),
                .long => |v| hashConstantValue(i64, .long, v),
                .ulong => |v| hashConstantValue(u64, .ulong, v),
                .float => |v| hashConstantValue(u32, .float, @bitCast(if (v == 0) @as(f32, 0) else v)),
                .double => |v| hashConstantValue(u64, .double, @bitCast(if (v == 0) @as(f64, 0) else v)),
            };
        }

        pub fn eql(_: CaseSetContext, a: Constant, b: Constant) bool {
            return std.meta.eql(a, b);
        }
    };

    fn hashConstantValue(comptime T: type, tag: Constant.Type, value: T) u64 {
        var hasher = std.hash.Wyhash.init(@backingInt(tag));
        hasher.update(std.mem.asBytes(&value));
        return hasher.final();
    }

    value: *Expr,
    body: *Stmt,
    label: Identifier,

    case_set: CaseSet,
    cases: std.ArrayList(SwitchCase),
    default_case: ?Identifier,
};

pub const SwitchCase = struct { ident: Identifier, value: Constant };

pub const Stmt = struct {
    tag: Tag,
    span: Span,

    pub const Tag = union(enum) {
        const While = struct { cond: *Expr, body: *Stmt, label: Identifier };

        @"return": *Expr,
        expr: *Expr,
        @"if": struct { cond: *Expr, if_true: *Stmt, if_false: ?*Stmt },
        null,
        goto: Identifier,
        label: struct { name: Identifier, stmt: *Stmt },
        compound: Block,
        @"break": ?Identifier,
        @"continue": ?Identifier,
        @"while": While,
        do_while: While,
        @"for": struct {
            init: ForInit,
            cond: ?*Expr,
            post: ?*Expr,
            body: *Stmt,
            label: Identifier,
        },
        @"switch": Switch,
        case: struct {
            value: Constant,
            label: Identifier,
            header_span: Span,
            stmt: *Stmt,
        },
        default_case: struct {
            label: Identifier,
            header_span: Span,
            stmt: *Stmt,
        },
    };
};

test "double 0 isnt equal to null pointer" {
    const expr = .{ .tag = .{ .literal = .{ .tag = .{ .double = 0.0 } } }, .span = .dummy(), .ty = .double };
    try std.testing.expect(!expr.isEqToNullPointer());
}

test "integer 0 is equal to null pointer" {
    const expr = .{ .tag = .{ .literal = .{ .tag = .{ .int = 0 } } }, .span = .dummy(), .ty = .int };
    try std.testing.expect(expr.isEqToNullPointer());
}
