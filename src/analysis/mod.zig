const std = @import("std");
const lib = @import("../root.zig");

const declarations = @import("declarations.zig");

pub const Error = error{ OutOfMemory, Invalid };
pub fn runAnalysis(program: *lib.ast.Program, state: *lib.State) Error!void {
    try declarations.resolveAllIdentifiers(program, state);
    try labelAllLoops(program, &state.diagnostics);

    if (!state.diagnostics.isEmpty()) {
        return Error.Invalid;
    }
}

fn recursivelyProcessStmt(T: type, stmt: *lib.ast.Stmt, state: T, f: *const fn (*lib.ast.Stmt, T) Error!T) Error!void {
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

fn labelAllLoops(program: *lib.ast.Program, diagnostics: *lib.Diagnostics) Error!void {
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
