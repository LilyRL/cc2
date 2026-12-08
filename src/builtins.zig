const std = @import("std");
const lib = @import("root.zig");

const Error = error{ OutOfMemory, Invalid };

pub const Builtin = enum(usize) {
    pub const Info = BuiltinInfo;
    pub const Store = Instantiations;

    isnan = 0,
    isinf = 1,

    pub fn fromStr(str: []const u8) ?Builtin {
        return str_to_builtin.get(str);
    }

    const Expansion = struct { return_type: lib.Type, func_ident: lib.Identifier };
    pub fn expand(self: Builtin, args: []*lib.ast.Expr, span: lib.Span, state: *lib.State, program: *lib.ast.Program) Error!Expansion {
        const types = try state.arena.alloc(lib.Type, args.len);
        for (args, types) |arg, *ty| ty.* = arg.ty;

        const key = Instantiations.Key{ .types = types, .builtin = self };
        if (program.builtin_instantiations.map.get(key)) |entry| {
            return .{ .return_type = entry.return_type, .func_ident = entry.func_ident };
        }

        const validate = ValidateContext{
            .span = span,
            .diagnostics = &state.diagnostics,
            .arena = state.arena,
            .identifiers = &state.identifiers,
        };
        const result = try self.info().is_valid(types, validate);
        const func_ident = try state.identifiers.random(@tagName(self));

        try program.builtin_instantiations.map.put(key, .{
            .func_ident = func_ident,
            .return_type = result.ret,
        });

        const expansion = ExpansionContext{ .span = span, .arena = state.arena };
        const body = try self.info().body(result.params, expansion);

        try program.declarations.append(state.arena, .{ .function = .{
            .name = func_ident,
            .params = result.params,
            .return_type = result.ret,
            .body = body,
            .storage_class = .static,
            .span = span,
            .name_span = span,
        } });

        return .{ .return_type = result.ret, .func_ident = func_ident };
    }

    fn info(self: Builtin) BuiltinInfo {
        return infos[@backingInt(self)];
    }
};

const Instantiations = struct {
    pub const Key = struct { types: []lib.Type, builtin: Builtin };
    pub const Entry = struct {
        func_ident: lib.Identifier,
        return_type: lib.Type,
    };

    const KeyContext = struct {
        pub fn hash(_: KeyContext, key: Key) u64 {
            var hasher = std.hash.Wyhash.init(0);
            const builtin_tag = @backingInt(key.builtin);
            hasher.update(std.mem.asBytes(&builtin_tag));
            for (key.types) |ty| {
                const type_tag = std.meta.activeTag(ty);
                hasher.update(std.mem.asBytes(&type_tag));
            }
            return hasher.final();
        }

        pub fn eql(_: KeyContext, a: Key, b: Key) bool {
            if (a.builtin != b.builtin or a.types.len != b.types.len) return false;
            for (a.types, b.types) |a_ty, b_ty| {
                if (!a_ty.eql(b_ty)) return false;
            }
            return true;
        }
    };

    map: std.HashMap(Key, Entry, KeyContext, 80),

    pub fn init(allocator: std.mem.Allocator) Instantiations {
        return .{ .map = std.HashMap(Key, Entry, KeyContext, 80).init(allocator) };
    }

    pub fn deinit(self: *Instantiations) void {
        self.map.deinit();
    }
};

const IsValidResult = struct { ret: lib.Type, params: []lib.ast.FunctionParameter };

const BuiltinInfo = struct {
    // return the builtin's return type, if valid
    is_valid: *const fn ([]lib.Type, ValidateContext) Error!IsValidResult,
    body: *const fn ([]lib.ast.FunctionParameter, ExpansionContext) lib.AllocError!lib.ast.Block,
};

const str_to_builtin: std.StaticStringMap(Builtin) = .initComptime(.{
    .{ "isnan", .isnan },
    .{ "__builtin_isnan", .isnan },
    .{ "isinf", .isinf },
    .{ "__builtin_isinf", .isinf },
});

const infos: [2]BuiltinInfo = .{
    // isnan
    BuiltinInfo{
        .is_valid = isnan_valid,
        .body = isnan_body,
    },
    // isinf
    BuiltinInfo{
        .is_valid = isinf_valid,
        .body = isinf_body,
    },
};

const ValidateContext = struct {
    span: lib.Span,
    diagnostics: *lib.Diagnostics,
    arena: std.mem.Allocator,
    identifiers: *lib.Identifier.Interner,

    fn report(self: ValidateContext, str: []const u8) Error!void {
        try self.diagnostics.addMessage(.builtin, str, self.span);
    }

    fn params(self: ValidateContext, types: []const lib.Type) Error![]lib.ast.FunctionParameter {
        const owned = try self.arena.alloc(lib.ast.FunctionParameter, types.len);
        for (types, owned) |ty, *param| {
            param.* = .{
                .name = try self.identifiers.random("builtin_arg"),
                .ty = ty,
                .span = self.span,
            };
        }
        return owned;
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

    fn block(self: *const ExpansionContext, stmts: []const *lib.ast.Stmt) lib.AllocError!lib.ast.Block {
        const items = try self.arena.alloc(lib.ast.BlockItem, stmts.len);
        for (stmts, items) |statement, *item| item.* = .{ .stmt = statement };
        return items;
    }
};

fn isnan_valid(types: []lib.Type, ctx: ValidateContext) Error!IsValidResult {
    if (types.len == 1 and types[0].isFloatingPoint()) {
        return .{
            .ret = .int,
            .params = try ctx.params(types),
        };
    } else {
        try ctx.report("builtin isnan requires a single floating point argument");
        return Error.Invalid;
    }
}

fn isnan_body(args: []lib.ast.FunctionParameter, ctx: ExpansionContext) lib.AllocError!lib.ast.Block {
    std.debug.assert(args.len == 1);
    const num = args[0];

    // return x != x;
    return try ctx.block(&.{
        try ctx.stmt(.{
            .@"return" = try ctx.expr(.{ .binary = .{
                .op = .ne,
                .lhs = try ctx.expr(.{ .variable = num.name }),
                .rhs = try ctx.expr(.{ .variable = num.name }),
            } }),
        }),
    });
}

fn isinf_valid(types: []lib.Type, ctx: ValidateContext) Error!IsValidResult {
    if (types.len == 1 and types[0].isFloatingPoint()) {
        return .{
            .ret = .int,
            .params = try ctx.params(types),
        };
    } else {
        try ctx.report("builtin isinf requires a single floating point argument");
        return Error.Invalid;
    }
}

fn isinf_body(args: []lib.ast.FunctionParameter, ctx: ExpansionContext) lib.AllocError!lib.ast.Block {
    std.debug.assert(args.len == 1);
    const num = args[0];

    // return x == +inf || x == -inf;
    const inf: lib.Constant = switch (num.ty) {
        .float => .{ .float = std.math.inf(f32) },
        .double => .{ .double = std.math.inf(f64) },
        else => unreachable,
    };

    const neg_inf: lib.Constant = switch (num.ty) {
        .float => .{ .float = -std.math.inf(f32) },
        .double => .{ .double = -std.math.inf(f64) },
        else => unreachable,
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
