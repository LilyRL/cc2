const lib = @import("../root.zig");
const std = @import("std");

const declarations = @import("declarations.zig");
const types = @import("types.zig");
const switch_cases = @import("switch.zig");

pub const resolveAllIdentifiers = declarations.resolveAllIdentifiers;
pub const checkAllTypes = types.checkAllTypes;
pub const collectAllSwitchCases = switch_cases.collectAllSwitchCases;

pub const Error = error{ OutOfMemory, Invalid };

pub const Stage = struct {
    name: []const u8,
    run: *const fn (*lib.ast.Program, *lib.State) Error!void,
};

pub const stages = [_]Stage{
    .{ .name = "resolve identifiers", .run = declarations.resolveAllIdentifiers },
    .{ .name = "check types", .run = types.checkAllTypes },
    .{ .name = "check for invalid lvalues", .run = checkForInvalidLValues },
    .{ .name = "check for nested functions", .run = checkForNestedFunctions },
    .{ .name = "label loops", .run = labelAllLoops },
    .{ .name = "rename labels", .run = renameAllLabels },
    .{ .name = "check if gotos point somewhere valid", .run = checkIfAllGotosPointSomewhereValid },
    .{ .name = "collect switch cases", .run = switch_cases.collectAllSwitchCases },
    // this unfortunately changes behaviour, fails test round_trip_casts
    // .{ .name = "remove redundant casts", .run = removeRedundantCasts },
};

pub fn runAnalysis(program: *lib.ast.Program, state: *lib.State) Error!void {
    for (stages) |stage| {
        try stage.run(program, state);

        if (!state.diagnostics.isEmpty()) {
            return Error.Invalid;
        }
    }
}

pub fn processProgramStmt(T: type, program: *lib.ast.Program, state: T, f: *const fn (*lib.ast.Stmt, T) Error!T) Error!void {
    var functions = program.functionIter();
    while (functions.next()) |func| {
        if (func.body) |body| {
            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(T, s, state, f),
                    .decl => {},
                }
            }
        }
    }
}

pub fn processProgramExpr(T: type, program: *lib.ast.Program, state: T, f: *const fn (*lib.ast.Expr, T) Error!T) Error!void {
    var functions = program.functionIter();
    while (functions.next()) |func| {
        if (func.body) |body| {
            for (body) |item| {
                switch (item) {
                    .stmt => |s| try processStatementExpressions(T, s, state, f),
                    .decl => |decl| switch (decl) {
                        .variable => |v| {
                            if (v.init) |init| try processExpr(T, init, state, f);
                        },
                        .function => {},
                    },
                }
            }
        }
    }
}

pub fn processStatementExpressions(T: type, stmt: *lib.ast.Stmt, state: T, f: *const fn (*lib.ast.Expr, T) Error!T) Error!void {
    switch (stmt.tag) {
        .@"return", .expr => |expr| try processExpr(T, expr, state, f),
        .null, .goto, .@"break", .@"continue" => {},
        .label => |s| try processStatementExpressions(T, s.stmt, state, f),
        .@"for" => |s| {
            switch (s.init) {
                .decl => |decl| {
                    if (decl.init) |init| try processExpr(T, init, state, f);
                },
                .expr => |expr| try processExpr(T, expr, state, f),
                .none => {},
            }

            if (s.cond) |cond| try processExpr(T, cond, state, f);
            if (s.post) |post| try processExpr(T, post, state, f);

            try processStatementExpressions(T, s.body, state, f);
        },
        .@"switch" => |s| {
            try processExpr(T, s.value, state, f);
            try processStatementExpressions(T, s.body, state, f);
        },
        .case => |s| try processStatementExpressions(T, s.stmt, state, f),
        .default_case => |s| try processStatementExpressions(T, s.stmt, state, f),
        .@"if" => |s| {
            try processExpr(T, s.cond, state, f);
            try processStatementExpressions(T, s.if_true, state, f);
            if (s.if_false) |if_false| {
                try processStatementExpressions(T, if_false, state, f);
            }
        },
        .compound => |block| {
            for (block) |item| {
                switch (item) {
                    .stmt => |s| try processStatementExpressions(T, s, state, f),
                    .decl => |decl| switch (decl) {
                        .variable => |v| {
                            if (v.init) |init| try processExpr(T, init, state, f);
                        },
                        .function => {},
                    },
                }
            }
        },
        .@"while", .do_while => |w| {
            try processExpr(T, w.cond, state, f);
            try processStatementExpressions(T, w.body, state, f);
        },
    }
}

fn processExpr(T: type, expr: *lib.ast.Expr, state: T, f: *const fn (*lib.ast.Expr, T) Error!T) Error!void {
    const new_state = try f(expr, state);
    switch (expr.tag) {
        .variable, .literal => {},
        .cast => |c| try processExpr(T, c.expr, new_state, f),
        .unary => |u| try processExpr(T, u.expr, new_state, f),
        .binary => |b| {
            try processExpr(T, b.lhs, new_state, f);
            try processExpr(T, b.rhs, new_state, f);
        },
        .assignment => |a| {
            try processExpr(T, a.target, new_state, f);
            try processExpr(T, a.value, new_state, f);
        },
        .prefix, .postfix => |p| try processExpr(T, p.target, new_state, f),
        .conditional => |c| {
            try processExpr(T, c.cond, new_state, f);
            try processExpr(T, c.if_true, new_state, f);
            try processExpr(T, c.if_false, new_state, f);
        },
        .call => |c| for (c.args) |arg| try processExpr(T, arg, new_state, f),
        .builtin => |b| for (b.args) |arg| try processExpr(T, arg, new_state, f),
    }
}

pub fn recursivelyProcessStmt(T: type, stmt: *lib.ast.Stmt, state: T, f: *const fn (*lib.ast.Stmt, T) Error!T) Error!void {
    const new_state = try f(stmt, state);
    switch (stmt.tag) {
        .@"return", .expr, .null, .goto, .@"break", .@"continue" => {},
        .label => |s| try recursivelyProcessStmt(T, s.stmt, new_state, f),
        .@"for" => |s| try recursivelyProcessStmt(T, s.body, new_state, f),
        .@"switch" => |s| try recursivelyProcessStmt(T, s.body, new_state, f),
        .case => |s| try recursivelyProcessStmt(T, s.stmt, new_state, f),
        .default_case => |s| try recursivelyProcessStmt(T, s.stmt, new_state, f),
        .@"if" => |s| {
            try recursivelyProcessStmt(T, s.if_true, new_state, f);
            if (s.if_false) |if_false| {
                try recursivelyProcessStmt(T, if_false, new_state, f);
            }
        },
        .compound => |block| {
            for (block) |item| {
                switch (item) {
                    .decl => {},
                    .stmt => |s| try recursivelyProcessStmt(T, s, new_state, f),
                }
            }
        },
        .@"while", .do_while => |w| {
            try recursivelyProcessStmt(T, w.body, new_state, f);
        },
    }
}

pub fn checkForNestedFunctions(program: *lib.ast.Program, compiler_state: *lib.State) Error!void {
    const State = struct {
        diagnostics: *lib.Diagnostics,

        const Self = @This();

        fn process(stmt: *lib.ast.Stmt, state: Self) Error!Self {
            switch (stmt.tag) {
                .compound => |block| try checkNestedFunctionsInBlock(block, state.diagnostics),
                else => {},
            }
            return state;
        }
    };

    var functions = program.functionIter();
    while (functions.next()) |func| {
        if (func.body) |body| {
            try checkNestedFunctionsInBlock(body, &compiler_state.diagnostics);

            const state = State{ .diagnostics = &compiler_state.diagnostics };
            for (body) |item| {
                switch (item) {
                    .stmt => |stmt| try recursivelyProcessStmt(State, stmt, state, State.process),
                    .decl => {},
                }
            }
        }
    }
}

fn checkNestedFunctionsInBlock(block: lib.ast.Block, diagnostics: *lib.Diagnostics) Error!void {
    for (block) |item| {
        switch (item) {
            .decl => |decl| switch (decl) {
                .function => |func| {
                    if (func.body != null) {
                        try diagnostics.addMessage(.analysis, "function definition is not allowed in local scope", func.name_span);
                    }
                },
                .variable => {},
            },
            .stmt => {},
        }
    }
}

pub fn labelAllLoops(program: *lib.ast.Program, compiler_state: *lib.State) Error!void {
    const State = struct {
        closest_breakable: ?lib.Identifier,
        closest_continuable: ?lib.Identifier,
        diagnostics: *lib.Diagnostics,

        const Self = @This();
        fn process(stmt: *lib.ast.Stmt, immutable: Self) Error!Self {
            var state = immutable;
            switch (stmt.tag) {
                .@"break" => |*b| {
                    if (state.closest_breakable) |name| {
                        b.* = name;
                    } else {
                        try state.diagnostics.addMessage(.analysis, "'break' outside of a loop or switch", stmt.span);
                    }
                    return state;
                },
                .@"continue" => |*c| {
                    if (state.closest_continuable) |name| {
                        c.* = name;
                    } else {
                        try state.diagnostics.addMessage(.analysis, "'continue' outside of a loop", stmt.span);
                    }
                    return state;
                },
                .@"while", .do_while => |w| {
                    state.closest_breakable = w.label;
                    state.closest_continuable = w.label;
                    return state;
                },
                .@"for" => |f| {
                    state.closest_breakable = f.label;
                    state.closest_continuable = f.label;
                    return state;
                },
                .@"switch" => |s| {
                    state.closest_breakable = s.label;
                    return state;
                },
                else => return state,
            }
        }

        fn new(d: *lib.Diagnostics) Self {
            return .{
                .closest_breakable = null,
                .closest_continuable = null,
                .diagnostics = d,
            };
        }
    };

    var functions = program.functionIter();
    while (functions.next()) |f| {
        if (f.body) |body| {
            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(State, s, State.new(&compiler_state.diagnostics), State.process),
                    .decl => {},
                }
            }
        }
    }
}

pub fn renameAllLabels(program: *lib.ast.Program, compiler_state: *lib.State) Error!void {
    const State = struct {
        function_name: lib.Identifier,
        interner: *lib.Identifier.Interner,

        const Self = @This();
        fn process(stmt: *lib.ast.Stmt, state: Self) Error!Self {
            switch (stmt.tag) {
                .label => |*l| {
                    l.name = try state.interner.addPrefix(l.name, state.function_name);
                    return state;
                },
                .goto => |*i| {
                    i.* = try state.interner.addPrefix(i.*, state.function_name);
                    return state;
                },
                else => return state,
            }
        }

        fn new(name: lib.Identifier, i: *lib.Identifier.Interner) Self {
            return .{
                .function_name = name,
                .interner = i,
            };
        }
    };

    var functions = program.functionIter();
    while (functions.next()) |f| {
        if (f.body) |body| {
            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(State, s, State.new(f.name, &compiler_state.identifiers), State.process),
                    .decl => {},
                }
            }
        }
    }
}

pub fn checkIfAllGotosPointSomewhereValid(program: *lib.ast.Program, compiler_state: *lib.State) Error!void {
    const State = struct {
        labels: *std.AutoHashMap(lib.Identifier, lib.Span),
        diagnostics: *lib.Diagnostics,

        const Self = @This();
        fn collectLabels(stmt: *lib.ast.Stmt, state: Self) Error!Self {
            switch (stmt.tag) {
                .label => |l| {
                    if (state.labels.get(l.name)) |other_span| {
                        try state.diagnostics.add(.{ .span = stmt.span, .message = "duplicate label", .stage = .analysis, .labels = &.{.{
                            .message = "previous definition here",
                            .span = other_span,
                        }} });
                        return Error.Invalid;
                    } else {
                        try state.labels.put(l.name, stmt.span);
                    }

                    return state;
                },
                else => return state,
            }
        }

        fn checkGotos(stmt: *lib.ast.Stmt, state: Self) Error!Self {
            switch (stmt.tag) {
                .goto => |i| {
                    if (!state.labels.contains(i)) {
                        try state.diagnostics.addMessage(.analysis, "undeclared goto target", stmt.span);
                        return Error.Invalid;
                    }
                    return state;
                },
                else => return state,
            }
        }
    };

    var func_iter = program.functionIter();
    while (func_iter.next()) |func| {
        if (func.body) |body| {
            var labels = std.AutoHashMap(lib.Identifier, lib.Span).init(compiler_state.gpa);
            defer labels.deinit();
            const label_state = State{ .diagnostics = &compiler_state.diagnostics, .labels = &labels };

            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(State, s, label_state, State.collectLabels),
                    .decl => {},
                }
            }

            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(State, s, label_state, State.checkGotos),
                    .decl => {},
                }
            }
        }
    }
}

pub fn checkForInvalidLValues(program: *lib.ast.Program, compiler_state: *lib.State) Error!void {
    const Checker = struct {
        diagnostics: *lib.Diagnostics,

        const Self = @This();
        fn run(expr: *lib.ast.Expr, state: Self) Error!Self {
            switch (expr.tag) {
                .assignment => |a| {
                    switch (a.target.tag) {
                        .variable => {
                            // tick!
                        },
                        else => try state.diagnostics.addMessage(.analysis, "invalid lvalue", expr.span),
                    }

                    return state;
                },
                .prefix, .postfix => |p| {
                    switch (p.target.tag) {
                        .variable => {},
                        else => try state.diagnostics.addMessage(.analysis, "invalid lvalue", p.target.span),
                    }

                    return state;
                },
                else => return state,
            }
        }
    };
    return processProgramExpr(Checker, program, .{ .diagnostics = &compiler_state.diagnostics }, Checker.run);
}

// i may be wrong but i think we are always fine to remove a nested cast.
pub fn removeRedundantCasts(program: *lib.ast.Program, _: *lib.State) Error!void {
    const Checker = struct {
        fn removeNested(expr: *lib.ast.Expr, _: void) Error!void {
            switch (expr.tag) {
                .cast => |*outer_cast| {
                    switch (outer_cast.expr.tag) {
                        .cast => |inner_cast| {
                            const inner_expr = inner_cast.expr;
                            outer_cast.expr = inner_expr;
                        },
                        else => {},
                    }
                },
                else => {},
            }
        }

        fn removeRedundant(expr: *lib.ast.Expr, _: void) Error!void {
            switch (expr.tag) {
                .cast => |cast| {
                    if (cast.target_type.eql(cast.expr.ty)) {
                        expr.* = cast.expr.*;
                    }
                },
                else => {},
            }
        }
    };

    try processProgramExpr(void, program, {}, Checker.removeNested);
    try processProgramExpr(void, program, {}, Checker.removeRedundant);
}
