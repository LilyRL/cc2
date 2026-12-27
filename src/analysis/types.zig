const lib = @import("../root.zig");
const std = @import("std");

const Error = lib.analysis.Error;
const ast = lib.ast;

const State = struct {
    diagnostics: *lib.Diagnostics,
    symbols: *lib.Symbols,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    compiler_state: *lib.State,
    program: *ast.Program,
};

pub fn checkAllTypes(program: *ast.Program, compiler_state: *lib.State) Error!void {
    const check_state = State{
        .diagnostics = &compiler_state.diagnostics,
        .symbols = &compiler_state.symbols,
        .gpa = compiler_state.gpa,
        .arena = compiler_state.arena,
        .compiler_state = compiler_state,
        .program = program,
    };

    // we use a while here, because we may be adding more declarations to the program from builtin expansion, and we want those to also be typechecked
    var i: usize = 0;
    while (i < program.declarations.items.len) : (i += 1) {
        switch (program.declarations.items[i]) {
            .variable => |*v| try checkGlobalVariableDeclaration(v, check_state),
            .function => |*f| try checkFunctionDeclaration(f, check_state),
        }
    }

    if (compiler_state.diagnostics.diagnostics.items.len != 0) {
        return Error.Invalid;
    }
}

fn checkGlobalVariableDeclaration(decl_ptr: *const ast.VariableDeclaration, state: State) Error!void {
    // Copy the declaration because checking its initializer may expand builtins and invalidate pointers into program.declarations.
    const decl = decl_ptr.*;
    var initial_value = try resolveInit(&decl, state, .global);
    var is_global = !(decl.storage_class == .static);

    if (state.symbols.get(decl.name)) |old_decl| {
        if (old_decl.ty == .function) {
            try state.diagnostics.add(.{
                .stage = .typecheck,
                .message = "function redeclared as a variable",
                .span = decl.span,
                .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
            });
        } else if (old_decl.ty.notEql(decl.ty)) {
            try state.diagnostics.add(.{
                .stage = .typecheck,
                .message = "variable redeclared with a different type",
                .span = decl.span,
                .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
            });
        }

        if (decl.storage_class == .@"extern") {
            is_global = old_decl.attributes.isGlobal();
        } else if (old_decl.attributes.isGlobal() != is_global) {
            try state.diagnostics.add(.{
                .stage = .typecheck,
                .message = "variable redeclared with a different storage class",
                .span = decl.span,
                .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
            });
        }

        if (old_decl.attributes.initialValue()) |old_init| {
            const old_has_init = old_init == .constant or old_init == .pending;
            const new_has_init = initial_value == .constant or initial_value == .pending;

            if (old_has_init) {
                if (new_has_init) {
                    try state.diagnostics.add(.{
                        .stage = .typecheck,
                        .message = "variable redeclared with an initializer",
                        .span = decl.span,
                        .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                    });
                } else {
                    initial_value = old_init;
                }
            } else if (!new_has_init and old_init == .tentitive) {
                initial_value = .tentitive;
            }
        }
    }

    const attributes = lib.symbols.SymbolAttributes{ .static = .{ .init = initial_value, .global = is_global } };
    const declared_at = if (state.symbols.get(decl.name)) |old| old.declared_at else decl.span;

    try state.symbols.put(decl.name, .{
        .attributes = attributes,
        .ty = decl.ty,
        .declared_at = declared_at,
    });
}

fn checkLocalVariableDeclaration(decl: *ast.VariableDeclaration, state: State) Error!void {
    var init_checked = false;

    if (decl.storage_class == .@"extern") {
        if (decl.init != null) {
            try state.diagnostics.addMessage(.analysis, "initializer on local extern variable declaration", decl.span);
        }

        if (state.symbols.get(decl.name)) |old_decl| {
            if (old_decl.ty.notEql(decl.ty)) {
                try state.diagnostics.add(.{
                    .stage = .typecheck,
                    .message = "variable redeclared with a different type",
                    .span = decl.span,
                    .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                });
            }
        } else {
            try state.symbols.put(decl.name, .{
                .attributes = .{ .static = .{ .init = .none, .global = true } },
                .ty = decl.ty,
                .declared_at = decl.span,
            });
        }
    } else if (decl.storage_class == .static) {
        const initial_value = try resolveInit(decl, state, .local);
        // resolveInit already type checked the initializer.
        init_checked = decl.init != null;
        try state.symbols.put(decl.name, .{
            .attributes = .{ .static = .{ .init = initial_value, .global = false } },
            .ty = decl.ty,
            .declared_at = decl.span,
        });
    } else {
        try state.symbols.put(decl.name, .{
            .attributes = .local,
            .ty = decl.ty,
            .declared_at = decl.span,
        });
    }

    if (!init_checked) {
        if (decl.init) |init| {
            try checkExpr(init, state);
            try wrapImplicitCast(init, decl.ty, state.arena, state.diagnostics);
        }
    }
}

fn resolveInit(decl: *const ast.VariableDeclaration, state: State, scope: lib.symbols.Scope) Error!lib.symbols.InitialValue {
    if (decl.init) |expr| {
        try checkExpr(expr, state);
        try wrapImplicitCast(expr, decl.ty, state.arena, state.diagnostics);
        return .{ .pending = expr };
    } else if (scope == .global and decl.storage_class == .@"extern") {
        return .none;
    } else {
        return .tentitive;
    }
}

fn checkFunctionDeclaration(decl: *const ast.FunctionDeclaration, state: State) Error!void {
    const has_body = decl.body != null;
    var is_global = decl.storage_class != .static;

    var paremeters = try state.arena.alloc(lib.types.Type, decl.params.len);
    for (decl.params, 0..) |param, i|
        paremeters[i] = param.ty;
    var new = try state.arena.create(lib.types.FunctionType);
    new.* = lib.types.FunctionType{
        .parameters = paremeters,
        .return_type = decl.return_type,
        .defined = has_body,
    };

    if (state.symbols.get(decl.name)) |old_decl| {
        switch (old_decl.ty) {
            .function => |old| {
                new.defined = old.defined or has_body;

                if (!lib.utils.customEql(lib.Type, old.parameters, new.parameters)) {
                    try state.diagnostics.add(.{
                        .stage = .typecheck,
                        .message = "function redeclared with different parameters",
                        .span = decl.span,
                        .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                    });
                }

                if (old.return_type.notEql(new.return_type)) {
                    try state.diagnostics.add(.{
                        .stage = .typecheck,
                        .message = "function redeclared with a different return type",
                        .span = decl.span,
                        .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                    });
                }

                if (old.defined and has_body) {
                    try state.diagnostics.add(.{
                        .stage = .typecheck,
                        .message = "redefinition of function",
                        .span = decl.span,
                        .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                    });
                }

                if (old_decl.attributes.isGlobal() and decl.storage_class == .static) {
                    try state.diagnostics.add(.{
                        .stage = .typecheck,
                        .message = "static redeclaration follows non-static declaration",
                        .span = decl.span,
                        .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                    });
                }

                is_global = old_decl.attributes.isGlobal();
            },
            else => {
                try state.diagnostics.add(.{
                    .stage = .typecheck,
                    .message = "redeclared variable as a function",
                    .span = decl.span,
                    .labels = &.{.{ .span = old_decl.declared_at, .message = "previous declaration here" }},
                });
            },
        }
    }

    const attributes = lib.symbols.SymbolAttributes{ .function = .{ .defined = new.defined, .global = is_global } };
    const declared_at = if (state.symbols.get(decl.name)) |old| old.declared_at else decl.span;

    try state.symbols.put(decl.name, .{
        .attributes = attributes,
        .ty = .{ .function = new },
        .declared_at = declared_at,
    });

    for (decl.params) |param| {
        try state.symbols.put(param.name, .{
            .attributes = .local,
            .declared_at = param.span,
            .ty = param.ty,
        });
    }

    if (decl.body) |body| {
        try checkBlock(body, state, decl.return_type);
    }
}

fn checkBlock(block: []ast.BlockItem, state: State, function_return_type: lib.Type) Error!void {
    for (block) |*item| {
        try checkBlockItem(item, state, function_return_type);
    }
}

fn checkBlockItem(item: *ast.BlockItem, state: State, function_return_type: lib.Type) Error!void {
    switch (item.*) {
        .stmt => |s| try checkStmt(s, state, function_return_type),
        .decl => |*d| switch (d.*) {
            .variable => |*v| try checkLocalVariableDeclaration(v, state),
            .function => |*f| try checkFunctionDeclaration(f, state),
        },
    }
}

fn checkStmt(stmt: *ast.Stmt, state: State, function_return_type: lib.Type) Error!void {
    switch (stmt.tag) {
        .null, .@"break", .@"continue", .goto => {},
        .compound => |items| try checkBlock(items, state, function_return_type),
        .expr => |e| try checkExpr(e, state),
        .@"return" => |e| {
            try checkExpr(e, state);
            try wrapImplicitCast(e, function_return_type, state.arena, state.diagnostics);
        },
        .label => |l| try checkStmt(l.stmt, state, function_return_type),
        .case => |c| {
            if (!c.value.ty().isInteger()) {
                try state.diagnostics.addMessage(.typecheck, "switch case value must be an integer", c.header_span);
            }

            try checkStmt(c.stmt, state, function_return_type);
        },
        .default_case => |d| try checkStmt(d.stmt, state, function_return_type),
        .@"switch" => |s| {
            try checkExpr(s.value, state);

            if (!s.value.ty.isInteger()) {
                try state.diagnostics.addMessage(.typecheck, "switch case value must be an integer", s.value.span);
            }

            try checkStmt(s.body, state, function_return_type);
        },
        .@"if" => |i| {
            try checkExpr(i.cond, state);
            try checkStmt(i.if_true, state, function_return_type);
            if (i.if_false) |if_false| try checkStmt(if_false, state, function_return_type);
        },
        .@"while", .do_while => |w| {
            try checkExpr(w.cond, state);
            try checkStmt(w.body, state, function_return_type);
        },
        .@"for" => |*f| {
            switch (f.init) {
                .decl => |*d| try checkLocalVariableDeclaration(d, state),
                .expr => |e| try checkExpr(e, state),
                .none => {},
            }

            if (f.cond) |cond| try checkExpr(cond, state);
            if (f.post) |post| try checkExpr(post, state);
            try checkStmt(f.body, state, function_return_type);
        },
    }
}

fn checkExpr(expr: *ast.Expr, state: State) Error!void {
    switch (expr.tag) {
        .variable => |i| {
            const variable_type = state.symbols.get(i).?.ty;
            if (variable_type == .function) {
                try state.diagnostics.add(.{
                    .stage = .typecheck,
                    .message = "cannot use function as a variable",
                    .span = expr.span,
                    .labels = &.{.{ .span = state.symbols.get(i).?.declared_at, .message = "function declared here" }},
                });
                // we have to or it panics... duh
                expr.ty = .int;
            } else {
                expr.ty = variable_type;
            }
        },
        .literal => |l| expr.ty = l.ty(),
        .cast => |c| {
            try checkExpr(c.expr, state);
            if (!c.expr.canCastTo(c.target_type)) {
                try state.diagnostics.failWith(.typecheck, "invalid cast target", expr.span);
            }
            expr.ty = c.target_type;
        },
        .unary => |u| {
            try checkExpr(u.expr, state);

            if (!u.op.supportsType(u.expr)) {
                try state.diagnostics.failWith(
                    .typecheck,
                    try state.arena.print("operator '{s}' does not support type {s}", .{ @tagName(u.op), @tagName(u.expr.ty) }),
                    expr.span,
                );
            }

            expr.ty = switch (u.op) {
                .not => .int,
                else => u.expr.ty,
            };
        },
        .binary => |b| {
            try checkExpr(b.lhs, state);
            try checkExpr(b.rhs, state);

            if (!b.op.supportsType(b.lhs, b.rhs)) {
                try state.diagnostics.failWith(
                    .typecheck,
                    try state.arena.print(
                        "operator '{s}' does not support types {s} and {s}",
                        .{ @tagName(b.op), @tagName(b.lhs.ty), @tagName(b.rhs.ty) },
                    ),
                    expr.span,
                );
            }

            const is_float = b.lhs.ty.isFloatingPoint() or b.rhs.ty.isFloatingPoint();

            if (is_float and b.op.isBitwise()) {
                try state.diagnostics.addMessage(.typecheck, "bitwise operator on floating point value", expr.span);
            }

            if (is_float and b.op == .mod) {
                try state.diagnostics.addMessage(.typecheck, "cannot use modulus on floating point", expr.span);
            }

            if (b.op.isLogical()) {
                expr.ty = .int;
                return;
            }

            if (b.op.isShift()) {
                expr.ty = b.lhs.ty;
                return;
            }

            const common_type = b.lhs.commonType(b.rhs) orelse {
                try state.diagnostics.addMessage(.typecheck, "incompatible types. cannot be converted implicitly", expr.span);
                return Error.Invalid;
            };

            try wrapImplicitCast(b.lhs, common_type, state.arena, state.diagnostics);
            try wrapImplicitCast(b.rhs, common_type, state.arena, state.diagnostics);

            if (b.op.isComparison()) {
                expr.ty = .int;
            } else {
                expr.ty = common_type;
            }
        },
        .deref => |inner_expr| {
            try checkExpr(inner_expr, state);
            switch (inner_expr.ty) {
                .pointer => |inner_ty| expr.ty = inner_ty.*,
                else => try state.diagnostics.failWith(.typecheck, "cannot dereference non-pointer type", expr.span),
            }
        },
        .addr_of => |inner_expr| {
            try checkExpr(inner_expr, state);
            const new_type = lib.types.Type{ .pointer = try lib.utils.new(state.arena, inner_expr.ty) };
            expr.ty = new_type;
        },
        .prefix, .postfix => |p| {
            try checkExpr(p.target, state);
            expr.ty = p.target.ty;
        },
        .conditional => |c| {
            try checkExpr(c.cond, state);
            try checkExpr(c.if_true, state);
            try checkExpr(c.if_false, state);

            if (c.if_true.ty.notEql(c.if_false.ty)) {
                const common_type = c.if_true.commonType(c.if_false) orelse {
                    try state.diagnostics.addMessage(.typecheck, "incompatible types. cannot be converted implicitly", expr.span);
                    return Error.Invalid;
                };
                try wrapImplicitCast(c.if_true, common_type, state.arena, state.diagnostics);
                try wrapImplicitCast(c.if_false, common_type, state.arena, state.diagnostics);
                expr.ty = common_type;
            } else {
                expr.ty = c.if_true.ty;
            }
        },
        .assignment => |a| {
            try checkExpr(a.target, state);
            try checkExpr(a.value, state);
            try wrapImplicitCast(a.value, a.target.ty, state.arena, state.diagnostics);
            expr.ty = a.target.ty;
        },
        .compound_assignment => |a| {
            try checkExpr(a.target, state);
            try checkExpr(a.value, state);

            const lhs = try a.target.clone(state.arena);
            var binary = ast.Expr{
                .tag = .{ .binary = .{ .op = a.op.toBinary(), .lhs = lhs, .rhs = a.value } },
                .span = expr.span,
                .ty = undefined,
            };
            try checkExpr(&binary, state);

            try wrapImplicitCast(&binary, a.target.ty, state.arena, state.diagnostics);

            expr.ty = a.target.ty;
        },
        .call => |c| {
            const function_type = state.symbols.get(c.name).?.ty;

            switch (function_type) {
                .function => |f| {
                    if (f.parameters.len != c.args.len) {
                        try state.diagnostics.add(.{
                            .stage = .typecheck,
                            .message = "function called with wrong number of arguments",
                            .span = expr.span,
                            .labels = &.{.{ .span = state.symbols.get(c.name).?.declared_at, .message = "function declared here" }},
                        });
                    }

                    const matched = @min(c.args.len, f.parameters.len);
                    for (c.args[0..matched], f.parameters[0..matched]) |arg, param_type| {
                        try checkExpr(arg, state);
                        try wrapImplicitCast(arg, param_type, state.arena, state.diagnostics);
                    }
                    for (c.args[matched..]) |arg| {
                        try checkExpr(arg, state);
                    }

                    expr.ty = f.return_type;
                },
                else => {
                    try state.diagnostics.add(.{
                        .stage = .typecheck,
                        .message = "attempted to call a non-function",
                        .span = expr.span,
                        .labels = &.{.{ .span = state.symbols.get(c.name).?.declared_at, .message = "variable declared here" }},
                    });
                    expr.ty = .int;
                },
            }
        },
        .builtin => |b| {
            for (b.args) |arg| try checkExpr(arg, state);

            // since builtins are only expanded here, they are not subject to any analysis that happens before typechecking,
            // but the identifiers in builtins are already random, so should be fine
            const expansion = try b.builtin.expand(
                b.args,
                expr.span,
                state.compiler_state,
                state.program,
            );

            expr.* = .{
                .span = expr.span,
                .tag = .{ .call = .{
                    .name = expansion.func_ident,
                    .args = b.args,
                } },
                .ty = expansion.return_type,
            };
        },
    }
}

// this function is pretty confusing, but it just wraps an expression in a cast, if nessecary.
// i managed to make it less confusing than the old rust version though, so hooray for me
fn wrapCast(expr: *ast.Expr, target: lib.Type, arena: std.mem.Allocator) Error!void {
    if (expr.ty.eql(target)) return;

    const old = try arena.create(ast.Expr);
    old.* = expr.*;
    const new = ast.Expr{
        .span = expr.span,
        .tag = .{ .cast = .{ .target_type = target, .expr = old } },
        .ty = target,
    };

    expr.* = new;
}

// for conversion by assignment
fn wrapImplicitCast(expr: *ast.Expr, target: lib.Type, arena: std.mem.Allocator, diagnostics: *lib.Diagnostics) Error!void {
    if (expr.ty.eql(target)) return;
    if (expr.ty.isArithmetic() and target.isArithmetic()) return wrapCast(expr, target, arena);
    if (expr.isEqToNullPointer() and target.isPointer()) return wrapCast(expr, target, arena);
    try diagnostics.failWith(.typecheck, "cannot convert type for assignment", expr.span);
}
