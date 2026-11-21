const lib = @import("../root.zig");
const std = @import("std");

const declarations = @import("declarations.zig");
const types = @import("types.zig");
pub const eval = @import("eval.zig").eval;
const switch_cases = @import("switch.zig");

pub const resolveAllIdentifiers = declarations.resolveAllIdentifiers;
pub const checkAllTypes = types.checkAllTypes;

pub const Error = error{ OutOfMemory, Invalid };
pub fn runAnalysis(program: *lib.ast.Program, state: *lib.State) Error!void {
    try switch_cases.collectAllSwitchCases(program, state);
    try declarations.resolveAllIdentifiers(program, state);
    try labelAllLoops(program, &state.diagnostics);
    try renameAllLabels(program, &state.identifiers);
    try checkIfAllGotosPointSomewhereValid(program, &state.diagnostics, state.gpa);
    try types.checkAllTypes(program, &state.diagnostics, state.gpa, state.arena, &state.symbols);

    if (!state.diagnostics.isEmpty()) {
        return Error.Invalid;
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

pub fn labelAllLoops(program: *lib.ast.Program, diagnostics: *lib.Diagnostics) Error!void {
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
                    .stmt => |s| try recursivelyProcessStmt(State, s, State.new(diagnostics), State.process),
                    .decl => {},
                }
            }
        }
    }
}

pub fn renameAllLabels(program: *lib.ast.Program, interner: *lib.Identifier.Interner) Error!void {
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
                    .stmt => |s| try recursivelyProcessStmt(State, s, State.new(f.name, interner), State.process),
                    .decl => {},
                }
            }
        }
    }
}

pub fn checkIfAllGotosPointSomewhereValid(program: *lib.ast.Program, diagnostics: *lib.Diagnostics, gpa: std.mem.Allocator) Error!void {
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
            var labels = std.AutoHashMap(lib.Identifier, lib.Span).init(gpa);
            defer labels.deinit();
            const state = State{ .diagnostics = diagnostics, .labels = &labels };

            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(State, s, state, State.collectLabels),
                    .decl => {},
                }
            }

            for (body) |item| {
                switch (item) {
                    .stmt => |s| try recursivelyProcessStmt(State, s, state, State.checkGotos),
                    .decl => {},
                }
            }
        }
    }
}
