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
        prefix: Fix,
        postfix: Fix,
        conditional: struct { cond: *Expr, if_true: *Expr, if_false: *Expr },
        call: struct { name: Identifier, args: []*Expr },
        builtin: struct { builtin: lib.Builtin, args: []*Expr },
    };

    /// true constants where Constant.isNullPtr() == true
    pub fn isEqToNullPointer(self: *Expr) bool {
        return switch (self.tag) {
            .literal => |c| c.isNullPtr(),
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

// ////////////////////////////////////////////////////////////////////////////
//                              Debug formatting                             //
///////////////////////////////////////////////////////////////////////////////

pub const Formatter = struct {
    const Self = @This();
    const Writer = std.Io.Writer;

    const Error = std.Io.Writer.Error;

    pub fn formatConstant(constant: Constant, writer: *Writer) Error!void {
        switch (constant) {
            .int => |n| try writer.print("const.int({d})", .{n}),
            .uint => |n| try writer.print("const.uint({d})", .{n}),
            .long => |n| try writer.print("const.long({d})", .{n}),
            .ulong => |n| try writer.print("const.ulong({d})", .{n}),
            .float => |n| try writer.print("const.float({d})", .{n}),
            .double => |n| try writer.print("const.double({d})", .{n}),
        }
    }

    pub fn formatExpression(self: *const Self, expr: *const Expr, writer: *Writer) Error!void {
        switch (expr.tag) {
            .variable => |i| try writer.print("ident({s})", .{i.str}),
            .literal => |c| try formatConstant(c, writer),
            .deref => |d| {
                try writer.writeAll("*");
                try self.formatExpression(d, writer);
            },
            .addr_of => |a| {
                try writer.writeAll("&");
                try self.formatExpression(a, writer);
            },
            .cast => |c| {
                try writer.writeAll("(");
                try self.formatExpression(c.expr, writer);
                try writer.print(") as {}", .{std.meta.activeTag(c.target_type)});
            },
            .unary => |u| {
                try writer.writeAll("(");
                try formatUnaryOperator(u.op, writer);
                try self.formatExpression(u.expr, writer);
                try writer.writeAll(")");
            },
            .binary => |b| {
                try writer.writeAll("(");
                try self.formatExpression(b.lhs, writer);
                try writer.writeAll(" ");
                try formatBinaryOperator(b.op, writer);
                try writer.writeAll(" ");
                try self.formatExpression(b.rhs, writer);
                try writer.writeAll(")");
            },
            .assignment => |a| {
                try self.formatExpression(a.target, writer);
                try writer.writeAll(" = ");
                try self.formatExpression(a.value, writer);
            },
            .prefix => |p| {
                try formatIncDec(p.op, writer);
                try writer.writeAll("(");
                try self.formatExpression(p.target, writer);
                try writer.writeAll(")");
            },
            .postfix => |p| {
                try writer.writeAll("(");
                try self.formatExpression(p.target, writer);
                try formatIncDec(p.op, writer);
                try writer.writeAll(")");
            },
            .conditional => |c| {
                try writer.writeAll("(");
                try self.formatExpression(c.cond, writer);
                try writer.writeAll(" ? ");
                try self.formatExpression(c.if_true, writer);
                try writer.writeAll(" : ");
                try self.formatExpression(c.if_false, writer);
                try writer.writeAll(")");
            },
            .call => |c| {
                try writer.writeAll(c.name.str);
                try writer.writeAll("(");
                for (c.args, 0..) |arg, i| {
                    if (i != 0) try writer.writeAll(", ");
                    try self.formatExpression(arg, writer);
                }
                try writer.writeAll(")");
            },
            .builtin => |b| {
                try writer.writeAll("__builtin_");
                try writer.writeAll(@tagName(b.builtin));
                try writer.writeAll("(");
                for (b.args, 0..) |arg, i| {
                    if (i != 0) try writer.writeAll(", ");
                    try self.formatExpression(arg, writer);
                }
                try writer.writeAll(")");
            },
        }
    }

    pub fn formatIncDec(op: IncDec, writer: *Writer) lib.WriterError!void {
        try writer.writeAll(switch (op) {
            .increment => "++",
            .decrement => "--",
        });
    }

    pub fn formatUnaryOperator(op: UnaryOperator, writer: *Writer) lib.WriterError!void {
        try writer.writeAll(switch (op) {
            .bitwise_not => "~",
            .negate => "-",
            .not => "!",
        });
    }

    pub fn formatBinaryOperator(op: BinaryOperator, writer: *Writer) lib.WriterError!void {
        try writer.writeAll(switch (op) {
            .add => "+",
            .sub => "-",
            .mul => "*",
            .div => "/",
            .mod => "%",
            .shl => "<<",
            .shr => ">>",
            .bit_and => "&",
            .bit_xor => "^",
            .bit_or => "|",
            .@"and" => "&&",
            .@"or" => "||",
            .eq => "==",
            .ne => "!=",
            .lt => "<",
            .le => "<=",
            .gt => ">",
            .ge => ">=",
            .assign => "=",
        });
    }

    pub fn formatType(ty: Type, writer: *Writer) lib.WriterError!void {
        try writer.writeAll(switch (ty) {
            .int => "int",
            .long => "long",
            .uint => "uint",
            .ulong => "ulong",
            .float => "float",
            .double => "double",
            .pointer => "pointer",
            .function => "function",
        });
    }

    pub fn formatStatement(self: *const Self, stmt: *const Stmt, writer: *Writer, indentation: usize) Error!void {
        if (stmt.tag == .label) {
            try indent(writer, indentation - 1);
        } else {
            try indent(writer, indentation);
        }

        switch (stmt.tag) {
            .@"return" => |expr| {
                try writer.writeAll("return ");
                try self.formatExpression(expr, writer);
                try writer.writeAll(";\n");
            },
            .expr => |expr| {
                try self.formatExpression(expr, writer);
                try writer.writeAll(";\n");
            },
            .null => {
                try writer.writeAll(";\n");
            },
            .goto => |l| {
                try writer.print("goto {s}", .{l.str});
                try writer.writeAll(";\n");
            },
            .label => |i| {
                try writer.print("{s}:\n", .{i.name.str});
                try self.formatStatement(i.stmt, writer, indentation);
            },
            .compound => |block| {
                try self.formatBlock(block, writer, indentation);
            },
            .@"break" => |i| {
                try writer.writeAll("break ");

                if (i) |ident| {
                    try writer.writeAll(ident.str);
                }

                try writer.writeAll(";\n");
            },
            .@"continue" => |i| {
                try writer.writeAll("continue ");

                if (i) |ident| {
                    try writer.writeAll(ident.str);
                }

                try writer.writeAll(";\n");
            },
            .@"while" => |w| {
                try writer.writeAll("while (");
                try self.formatExpression(w.cond, writer);
                try writer.print(") [{s}]: \n", .{w.label.str});
                try self.formatStatement(w.body, writer, indentation);
            },
            .do_while => |d| {
                try writer.print("do [{s}]: \n", .{d.label.str});
                try self.formatStatement(d.body, writer, indentation);
                try writer.writeAll(" while (");
                try self.formatExpression(d.cond, writer);
                try writer.writeAll(");\n");
            },
            .@"for" => |f| {
                try writer.writeAll("for (");
                switch (f.init) {
                    .decl => |decl| {
                        try self.formatVariableDeclaration(decl, writer, 0);
                    },
                    .expr => |expr| {
                        try self.formatExpression(expr, writer);
                    },
                    .none => {},
                }
                try writer.writeAll("; ");
                if (f.cond) |cond| {
                    try self.formatExpression(cond, writer);
                }
                try writer.writeAll("; ");
                if (f.post) |post| {
                    try self.formatExpression(post, writer);
                }
                try writer.print(") [{s}]: \n", .{f.label.str});
                try self.formatStatement(f.body, writer, indentation);
            },
            .@"switch" => |s| {
                try writer.writeAll("switch (");
                try self.formatExpression(s.value, writer);
                try writer.print(") [{s}]: \n", .{s.label.str});
                try self.formatStatement(s.body, writer, indentation);
            },
            .case => |c| {
                try writer.writeAll("case ");
                try formatConstant(c.value, writer);
                try writer.writeAll(";\n");
                try self.formatStatement(c.stmt, writer, indentation + 1);
            },
            .default_case => |d| {
                try writer.writeAll("default:\n");
                try self.formatStatement(d.stmt, writer, indentation + 1);
            },
            .@"if" => |i| {
                try writer.writeAll("if (");
                try self.formatExpression(i.cond, writer);
                try writer.writeAll(") \n");
                try self.formatStatement(i.if_true, writer, indentation);
                if (i.if_false) |if_false| {
                    try writer.writeAll(" else \n");
                    try self.formatStatement(if_false, writer, indentation);
                }
            },
        }
    }

    pub fn formatProgram(self: *const Self, program: *const Program, writer: *Writer) lib.WriterError!void {
        for (program.declarations.items) |decl| {
            try self.formatDeclaration(decl, writer, 0);
            try writer.writeAll("\n");
        }
    }

    pub fn formatDeclaration(self: *const Self, decl: Declaration, writer: *Writer, indentation: usize) lib.WriterError!void {
        switch (decl) {
            .function => |f| {
                try self.formatFunctionDeclaration(f, writer, indentation);
            },
            .variable => |v| {
                try self.formatVariableDeclaration(v, writer, indentation);
                try writer.writeAll(";\n");
            },
        }
    }

    pub fn formatFunctionDeclaration(self: *const Self, func: FunctionDeclaration, writer: *Writer, indentation: usize) lib.WriterError!void {
        try indent(writer, indentation);
        try formatType(func.return_type, writer);
        try writer.writeAll(" ");
        try writer.writeAll(func.name.str);
        try writer.writeAll("(");
        for (func.params, 0..) |param, i| {
            if (i != 0) try writer.writeAll(", ");
            try Self.formatFunctionParameter(param, writer);
        }
        try writer.writeAll(") ");

        if (func.body) |body| {
            try self.formatBlock(body, writer, 0);
        }
    }

    pub fn formatBlock(self: *const Self, block: Block, writer: *Writer, indentation: usize) Error!void {
        try writer.writeAll("{\n");
        for (block) |block_item| {
            try self.formatBlockItem(block_item, writer, indentation + 1);
        }
        try indent(writer, indentation);
        try writer.writeAll("}\n");
    }

    pub fn formatBlockItem(self: *const Self, block_item: BlockItem, writer: *Writer, indentation: usize) Error!void {
        switch (block_item) {
            .stmt => |stmt| {
                try self.formatStatement(stmt, writer, indentation);
            },
            .decl => |decl| {
                switch (decl) {
                    .variable => |v| {
                        try self.formatVariableDeclaration(v, writer, indentation);
                    },
                    .function => |f| {
                        try self.formatFunctionDeclaration(f, writer, indentation);
                    },
                }
                try writer.writeAll(";\n");
            },
        }
    }

    pub fn formatFunctionParameter(param: FunctionParameter, writer: *Writer) lib.WriterError!void {
        try formatType(param.ty, writer);
        try writer.writeAll(" ");
        try writer.writeAll(param.name.str);
    }

    fn indent(writer: *Writer, indentation: usize) lib.WriterError!void {
        for (0..indentation) |_| {
            try writer.writeAll("    ");
        }
    }

    pub fn formatVariableDeclaration(self: *const Self, var_decl: VariableDeclaration, writer: *Writer, indentation: usize) lib.WriterError!void {
        try indent(writer, indentation);
        try formatType(var_decl.ty, writer);
        try writer.writeAll(" ");
        try writer.writeAll(var_decl.name.str);
        if (var_decl.init) |init_expr| {
            try writer.writeAll(" = ");
            try self.formatExpression(init_expr, writer);
        }
    }
};
