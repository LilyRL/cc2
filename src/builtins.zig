const std = @import("std");
const lib = @import("root.zig");

const Error = error{ OutOfMemory, Invalid };

pub const Builtin = enum(usize) {
    is_nan = 0,
    is_inf = 1,

    pub fn fromStr(str: []const u8) ?Builtin {
        return str_to_builtin.get(str);
    }

    const Expansion = struct { return_type: lib.Type, body: lib.ast.Block };
    pub fn expand(self: Builtin, args: []lib.ast.FunctionParameter, span: lib.Span, state: lib.State) lib.AllocError!Expansion {
        const info = infos[@backingInt(self)];

        const types = []lib.Type{for (args) |arg| arg.ty};
        const validate = ValidateContext{ .span = span, .diagnostics = &state.diagnostics };
        const ret_type = info.is_valid(types, validate) orelse return lib.AllocError.Invalid;

        const expansion = ExpansionContext{ .span = span, .arena = state.arena };
        const body = try info.body(args, expansion);

        return .{ .return_type = ret_type, .body = body };
    }
};

pub const BuiltinInfo = struct {
    // return the builtin's return type, if valid
    is_valid: *const fn ([]lib.Type, ValidateContext) ?lib.Type,
    body: *const fn ([]lib.ast.FunctionParameter, ExpansionContext) lib.AllocError!lib.ast.Block,
};

const str_to_builtin: std.StaticStringMap(Builtin) = .initComptime(.{
    .{ "isnan", .is_nan },
    .{ "__builtin_isnan", .is_nan },
    .{ "isinf", .is_inf },
    .{ "__builtin_isinf", .is_inf },
});

const infos: []BuiltinInfo = .{
    // is_nan
    BuiltinInfo{
        .is_valid = isnan_valid,
        .body = isnan_body,
    },
    // is_inf
    BuiltinInfo{
        .is_valid = isinf_valid,
        .body = isinf_body,
    },
};

const ValidateContext = struct {
    span: lib.Span,
    diagnostics: *lib.Diagnostics,

    fn report(self: ValidateContext, str: []const u8) Error!void {
        try self.diagnostics.addMessage(.builtin, str, self.span);
    }
};

const ExpansionContext = struct {
    span: lib.Span,
    arena: std.mem.Allocator,

    fn expr(self: *const ExpansionContext, tag: lib.ast.Expr.Tag) lib.AllocError!*lib.ast.Expr {
        const ptr = try self.arena.create(lib.ast.Expr);
        ptr.* = .{
            .tag = tag,
            .span = self.span,
            // SAFETY: not read until after typechecking
            .ty = undefined,
        };

        return ptr;
    }

    fn stmt(self: *const ExpansionContext, tag: lib.ast.Stmt.Tag) lib.AllocError!*lib.ast.Stmt {
        const ptr = try self.arena.create(lib.ast.Stmt);
        ptr.* = .{
            .tag = tag,
            .span = self.span,
        };

        return ptr;
    }

    fn block(self: *const ExpansionContext, stmts: []const *lib.ast.Stmt) lib.AllocError!*lib.ast.Block {
        const owned = try self.arena.alloc(lib.ast.Stmt, stmts.len);
        std.mem.copyForwards(lib.ast.Stmt, owned, stmts);
        return owned;
    }
};

fn isnan_valid(types: []lib.Type, ctx: ValidateContext) bool {
    if (types.len == 1 and types[0].isFloatingPoint()) {
        return .int;
    } else {
        ctx.report("builtin isnan requires a single floating point arguement");
        return null;
    }
}

fn isnan_body(args: []lib.ast.FunctionParameter, ctx: ExpansionContext) lib.AllocError!lib.ast.Block {
    std.debug.assert(args.len == 1);
    const num = args[0];

    return try ctx.block(&.{
        try ctx.stmt(.{
            .@"return" = try ctx.expr(.{ .binary = .{
                .op = .eq,
                .lhs = try ctx.expr(.{ .variable = num.name }),
                .rhs = try ctx.expr(.{ .variable = num.name }),
            } }),
        }),
    });
}

fn isinf_valid(types: []lib.Type, ctx: ValidateContext) bool {
    if (types.len == 1 and types[0].isFloatingPoint()) {
        return .int;
    } else {
        ctx.report("builtin isnan requires a single floating point arguement");
        return null;
    }
}

fn isinf_body(args: []lib.ast.FunctionParameter, ctx: ExpansionContext) lib.AllocError!lib.ast.Block {
    std.debug.assert(args.len == 1);
    const num = args[0];

    const inf: lib.Constant = switch (num.ty) {
        .float => .{ .float = std.math.inf(f32) },
        .double => .{ .float = std.math.inf(f64) },
    };

    const neg_inf: lib.Constant = switch (num.ty) {
        .float => .{ .float = -std.math.inf(f32) },
        .double => .{ .float = -std.math.inf(f64) },
    };

    const lhs = try ctx.expr(.{
        .binary = .{
            .op = .eq,
            .lhs = try ctx.expr(.{ .variable = num.name }),
            .rhs = try ctx.expr(.{ .literal = inf }),
        },
    });

    const rhs = try ctx.expr(.{
        .binary = .{
            .op = .eq,
            .lhs = try ctx.expr(.{ .variable = num.name }),
            .rhs = try ctx.expr(.{ .literal = neg_inf }),
        },
    });

    return try ctx.block(&.{
        try ctx.stmt(.{
            .@"return" = try ctx.expr(.{ .binary = .{
                .op = .@"or",
                .lhs = lhs,
                .rhs = rhs,
            } }),
        }),
    });
}
