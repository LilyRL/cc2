const lib = @import("../root.zig");
const ast = lib.ast;
const Error = lib.AllocError;

const Identifier = lib.Identifier;
const Scope = lib.symbols.Scope;
const IdentifierMap = Identifier.HashMap(ScopedIdentifier);

const ScopedIdentifier = struct {
    resolved_name: Identifier,
    from_this_scope: bool,
    external_linkage: bool,
    defined: bool,
    declared_at: lib.Span,
};

const ResolveState = struct {
    interner: *lib.Identifier.Interner,
    diagnostics: *lib.Diagnostics,

    scope: IdentifierMap,

    fn createInnerState(self: *const ResolveState) lib.AllocError!ResolveState {
        return ResolveState{
            .interner = self.interner,
            .diagnostics = self.diagnostics,
            .scope = try createInnerScope(&self.scope),
        };
    }

    fn deinit(self: *ResolveState) void {
        self.scope.deinit();
    }
};

fn createInnerScope(outer_map: *const IdentifierMap) lib.AllocError!IdentifierMap {
    var map = try outer_map.clone();
    var iter = map.valueIterator();

    while (iter.next()) |value| {
        value.from_this_scope = false;
    }

    return map;
}

pub fn resolveAllIdentifiers(program: *ast.Program, state: *lib.State) Error!void {
    var resolve_state = ResolveState{
        .interner = &state.identifiers,
        .diagnostics = &state.diagnostics,
        .scope = IdentifierMap.init(state.gpa),
    };
    defer resolve_state.deinit();

    for (program.declarations.items) |*decl| {
        try resolveDeclaration(decl, &resolve_state, .global);
    }
}

fn resolveDeclaration(decl: *ast.Declaration, state: *ResolveState, scope: Scope) Error!void {
    switch (decl.*) {
        .function => |*f| {
            try resolveFunction(f, state, scope);
        },
        .variable => |*v| {
            try resolveVariableDeclaration(v, state, scope);
        },
    }
}

fn resolveFunction(func: *ast.FunctionDeclaration, state: *ResolveState, scope: Scope) Error!void {
    if (scope == .local and func.storage_class == .static) {
        try state.diagnostics.addMessage(.resolve, "function declared as static in local scope", func.name_span);
    }

    var defined = func.body != null;

    if (state.scope.get(func.name)) |prev_entry| {
        defined = defined or prev_entry.defined;

        if (prev_entry.from_this_scope and !prev_entry.external_linkage) {
            try state.diagnostics.add(.{
                .message = "function redeclared in the same scope",
                .labels = &[_]lib.Diagnostic.Label{
                    .{ .span = prev_entry.declared_at, .message = "previous declaration" },
                },
                .span = func.name_span,
                .stage = .resolve,
            });
        }
    }

    try state.scope.put(func.name, .{
        .resolved_name = func.name,
        .from_this_scope = true,
        .external_linkage = true,
        .defined = defined,
        .declared_at = func.name_span,
    });

    const something_to_resolve = func.params.len != 0 or func.body != null;
    if (something_to_resolve) {
        var inner_state = try state.createInnerState();
        defer inner_state.deinit();

        for (func.params) |*param| {
            try resolveVarLikeIdentifier(&param.name, null, param.span, &inner_state);
        }

        if (func.body) |block| {
            try resolveBlock(block, &inner_state);
        }
    }
}

fn resolveBlock(block: ast.Block, state: *ResolveState) Error!void {
    for (block) |*block_item| {
        switch (block_item.*) {
            .decl => |*decl| {
                try resolveDeclaration(decl, state, .local);
            },
            .stmt => |stmt| {
                try resolveStatement(stmt, state);
            },
        }
    }
}

fn resolveStatement(stmt: *ast.Stmt, state: *ResolveState) Error!void {
    switch (stmt.tag) {
        .@"return", .expr => |ret| {
            try resolveExpression(ret, state);
        },
        .compound => |block| {
            var inner_state = try state.createInnerState();
            defer inner_state.deinit();
            try resolveBlock(block, &inner_state);
        },
        .@"for" => |*f| {
            var inner_state = try state.createInnerState();
            defer inner_state.deinit();

            switch (f.init) {
                .expr => |e| {
                    try resolveExpression(e, &inner_state);
                },
                .decl => |*d| {
                    try resolveVariableDeclaration(d, &inner_state, .local);
                },
                .none => {},
            }

            if (f.cond) |c| {
                try resolveExpression(c, &inner_state);
            }

            if (f.post) |p| {
                try resolveExpression(p, &inner_state);
            }

            try resolveStatement(f.body, &inner_state);
        },
        .@"if" => |i| {
            try resolveExpression(i.cond, state);
            try resolveStatement(i.if_true, state);

            if (i.if_false) |e| {
                try resolveStatement(e, state);
            }
        },
        .@"switch" => |s| {
            try resolveExpression(s.value, state);
            try resolveStatement(s.body, state);
        },
        .@"while", .do_while => |w| {
            try resolveExpression(w.cond, state);
            try resolveStatement(w.body, state);
        },
        .case => |c| {
            try resolveStatement(c.stmt, state);
        },
        .default_case => |d| {
            try resolveStatement(d.stmt, state);
        },
        .label => |l| {
            try resolveStatement(l.stmt, state);
        },
        .@"break", .@"continue", .goto, .null => {},
    }
}

fn resolveExpression(expr: *ast.Expr, state: *ResolveState) Error!void {
    switch (expr.tag) {
        .assignment => |a| {
            try resolveExpression(a.target, state);
            try resolveExpression(a.value, state);
        },
        .compound_assignment => |a| {
            try resolveExpression(a.target, state);
            try resolveExpression(a.value, state);
        },
        .binary => |b| {
            try resolveExpression(b.lhs, state);
            try resolveExpression(b.rhs, state);
        },
        .call => |*c| {
            if (state.scope.get(c.name)) |prev| {
                c.name = prev.resolved_name;
            } else {
                try state.diagnostics.addMessage(.resolve, "undeclared function", expr.span);
            }

            for (c.args) |arg| {
                try resolveExpression(arg, state);
            }
        },
        .builtin => |b| for (b.args) |e| try resolveExpression(e, state),
        .conditional => |c| {
            try resolveExpression(c.cond, state);
            try resolveExpression(c.if_true, state);
            try resolveExpression(c.if_false, state);
        },
        .variable => |*v| {
            if (state.scope.get(v.*)) |prev| {
                v.* = prev.resolved_name;
            } else {
                try state.diagnostics.addMessage(.resolve, "undeclared variable", expr.span);
            }
        },
        .cast => |c| try resolveExpression(c.expr, state),
        .deref => |d| try resolveExpression(d, state),
        .addr_of => |a| try resolveExpression(a, state),
        .postfix => |p| try resolveExpression(p.target, state),
        .prefix => |p| try resolveExpression(p.target, state),
        .unary => |u| try resolveExpression(u.expr, state),
        .literal => {},
    }
}

fn resolveVarLikeIdentifier(name: *Identifier, init: ?*ast.Expr, span: lib.Span, state: *ResolveState) Error!void {
    if (state.scope.get(name.*)) |v| {
        if (v.from_this_scope) {
            try state.diagnostics.add(.{
                .message = "variable redeclared in the same scope",
                .labels = &[_]lib.Diagnostic.Label{
                    .{ .span = v.declared_at, .message = "previous declaration" },
                },
                .span = span,
                .stage = .resolve,
            });
        }
    }

    const unique_name = try state.interner.random(name.str);
    try state.scope.put(name.*, .{
        .resolved_name = unique_name,
        .from_this_scope = true,
        .external_linkage = false,
        .defined = true,
        .declared_at = span,
    });
    name.* = unique_name;

    if (init) |i| {
        try resolveExpression(i, state);
    }
}

fn resolveVariableDeclaration(decl: *ast.VariableDeclaration, state: *ResolveState, scope: Scope) Error!void {
    if (scope == .global) {
        try state.scope.put(decl.name, .{
            .resolved_name = decl.name,
            .from_this_scope = true,
            .external_linkage = true,
            .defined = true,
            .declared_at = decl.span,
        });
    } else {
        if (state.scope.get(decl.name)) |prev_decl| {
            if (prev_decl.from_this_scope) {
                const is_valid = prev_decl.external_linkage and decl.storage_class == .@"extern";
                if (!is_valid) {
                    try state.diagnostics.add(.{
                        .stage = .resolve,
                        .message = "conflicting declarations for local variable",
                        .span = decl.span,
                        .labels = &[_]lib.Diagnostic.Label{
                            .{ .span = prev_decl.declared_at, .message = "previous declaration here" },
                        },
                    });
                }
            }
        }

        if (decl.storage_class == .@"extern") {
            try state.scope.put(decl.name, .{
                .resolved_name = decl.name,
                .from_this_scope = true,
                .external_linkage = true,
                .defined = true,
                .declared_at = decl.span,
            });
        } else {
            const new_name = try state.interner.random(decl.name.str);
            try state.scope.put(decl.name, .{
                .resolved_name = new_name,
                .from_this_scope = true,
                .external_linkage = false,
                .defined = true,
                .declared_at = decl.span,
            });
            decl.name = new_name;
        }
    }

    if (decl.init) |init| {
        try resolveExpression(init, state);
    }
}
