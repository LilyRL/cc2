const lib = @import("../root.zig");
const ast = lib.ast;

const Error = lib.analysis.Error;

pub fn evaluatePendingInitializers(program: *ast.Program, state: *lib.State) Error!void {
    for (program.declarations.items) |decl| {
        switch (decl) {
            .variable => |variable| try evaluateVariable(variable.name, program, state),
            .function => |function| {
                if (function.body) |body| try evaluateBlock(body, program, state);
            },
        }
    }
}

fn evaluateVariable(name: lib.Identifier, program: *ast.Program, state: *lib.State) Error!void {
    const symbol = state.symbols.getPtr(name) orelse return;

    const pending = switch (symbol.attributes) {
        .static => |attributes| switch (attributes.init) {
            .pending => |expr| expr,
            else => return,
        },
        else => return,
    };

    const ty = symbol.ty;
    const constant = try lib.tacky.evaluateConstantExpression(pending, program, state);
    const casted = constant.castToType(ty) orelse return state.diagnostics.failWith(.typecheck, "cannot cast by assignment", pending.span);

    const updated = state.symbols.getPtr(name) orelse return;
    switch (updated.attributes) {
        .static => |*attributes| attributes.init = .{ .constant = lib.symbols.StaticInit.fromConstant(casted) },
        else => {},
    }
}

fn evaluateBlock(block: ast.Block, program: *ast.Program, state: *lib.State) Error!void {
    for (block) |item| {
        switch (item) {
            .decl => |decl| switch (decl) {
                .variable => |variable| try evaluateVariable(variable.name, program, state),
                .function => {},
            },
            .stmt => |stmt| try evaluateStmt(stmt, program, state),
        }
    }
}

fn evaluateStmt(stmt: *ast.Stmt, program: *ast.Program, state: *lib.State) Error!void {
    switch (stmt.tag) {
        .compound => |block| try evaluateBlock(block, program, state),
        .label => |label| try evaluateStmt(label.stmt, program, state),
        .case => |case| try evaluateStmt(case.stmt, program, state),
        .default_case => |case| try evaluateStmt(case.stmt, program, state),
        .@"if" => |if_stmt| {
            try evaluateStmt(if_stmt.if_true, program, state);
            if (if_stmt.if_false) |if_false| try evaluateStmt(if_false, program, state);
        },
        .@"for" => |for_stmt| {
            switch (for_stmt.init) {
                .decl => |decl| try evaluateVariable(decl.name, program, state),
                .expr, .none => {},
            }
            try evaluateStmt(for_stmt.body, program, state);
        },
        .@"while", .do_while => |while_stmt| try evaluateStmt(while_stmt.body, program, state),
        .@"switch" => |switch_stmt| try evaluateStmt(switch_stmt.body, program, state),
        .@"return", .expr, .null, .goto, .@"break", .@"continue" => {},
    }
}
