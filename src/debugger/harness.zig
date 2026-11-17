const lib = @import("cc2");
const std = @import("std");
const Io = std.Io;
const AppState = app.State;
const app = @import("app.zig");
const ast = lib.ast;

pub fn compile(init: std.process.Init, app_state: *AppState) !void {
    const gpa = init.gpa;
    const arena = init.arena;
    const io = init.io;

    var out_buffer: [4096]u8 = undefined;
    var buffered_out = Io.File.stdout().writer(io, &out_buffer);
    const stdout = &buffered_out.interface;
    defer stdout.flush() catch {};

    var err_buffer: [1024]u8 = undefined;
    var buffered_err = Io.File.stderr().writer(io, &err_buffer);
    const stderr = &buffered_err.interface;
    defer stderr.flush() catch {};

    const args = try lib.CompilerArgs.parse(init.minimal.args, gpa, stdout, stderr);
    var state = lib.State.init(gpa, arena.allocator());
    errdefer app_state.compiler_state = state;

    const file_id = try state.openFile(args.input_path, io);
    const tokens = try state.lex(file_id);
    const preprocessed = try lib.preprocessTokens(tokens.items, &state, io);
    const program = try lib.parse(preprocessed.items, &state);

    try runAnalysis(&state, app_state, &program);

    app_state.tokens = tokens;
    app_state.preprocessed_tokens = preprocessed;
    app_state.ast = program;
    app_state.files = state.files.list.items;
    app_state.compiler_state = state;

    return;
}

fn runAnalysis(state: *lib.State, app_state: *AppState, program: *const lib.ast.Program) lib.analysis.Error!void {
    const StageFunction = *const fn (*const lib.ast.Program, *lib.State, *AppState) lib.analysis.Error!lib.ast.Program;

    var stages = std.ArrayList(app.AnalysisStage).empty;
    errdefer stages.deinit(state.gpa);

    var last: *const lib.ast.Program = program;

    const functions: []const StageFunction = &.{ resolveAllIdentifiers, labelAllLoops, renameAllLabels, checkIfAllGotosPointSomewhereValid, checkTypes };
    const names: []const []const u8 = &.{ "resolve identifiers", "label loops", "rename labels", "check if gotos point somewhere valid", "check types" };
    for (functions, names) |f, name| {
        const new = try f(last, state, app_state);
        try stages.append(state.gpa, .{
            .name = name,
            .program = new,
        });
        last = &stages.lastPtr().?.program;
    }

    app_state.analysis = stages;
}

fn resolveAllIdentifiers(last: *const lib.ast.Program, state: *lib.State, app_state: *AppState) lib.analysis.Error!lib.ast.Program {
    _ = app_state;
    var new = try cloneProgram(last, state.arena);
    try lib.analysis.resolveAllIdentifiers(&new, state);
    return new;
}

fn labelAllLoops(last: *const lib.ast.Program, state: *lib.State, app_state: *AppState) lib.analysis.Error!lib.ast.Program {
    _ = app_state;
    var new = try cloneProgram(last, state.arena);
    try lib.analysis.labelAllLoops(&new, &state.diagnostics);
    return new;
}

fn renameAllLabels(last: *const lib.ast.Program, state: *lib.State, app_state: *AppState) lib.analysis.Error!lib.ast.Program {
    _ = app_state;
    var new = try cloneProgram(last, state.arena);
    try lib.analysis.renameAllLabels(&new, &state.identifiers);
    return new;
}

fn checkIfAllGotosPointSomewhereValid(last: *const lib.ast.Program, state: *lib.State, app_state: *AppState) lib.analysis.Error!lib.ast.Program {
    _ = app_state;
    var new = try cloneProgram(last, state.arena);
    try lib.analysis.checkIfAllGotosPointSomewhereValid(&new, &state.diagnostics, state.gpa);
    return new;
}

fn checkTypes(last: *const lib.ast.Program, state: *lib.State, app_state: *AppState) lib.analysis.Error!lib.ast.Program {
    var new = try cloneProgram(last, state.arena);
    const symbols = try lib.analysis.checkAllTypes(&new, &state.diagnostics, state.gpa, state.arena);
    app_state.symbols = symbols;
    return new;
}

// im not going to lie, this program cloner thing was entirely written by AI. seems like a good use for it, since it is a well defined problem,
// without many subjective decisions to be made, and it would be super boring to write myself.
pub fn cloneProgram(program: *const ast.Program, allocator: std.mem.Allocator) std.mem.Allocator.Error!ast.Program {
    var cloner = ProgramCloner9000{ .allocator = allocator };
    return cloner.cloneProgram(program);
}

const ProgramCloner9000 = struct {
    const Self = @This();

    allocator: std.mem.Allocator,

    fn cloneProgram(self: *Self, program: *const ast.Program) std.mem.Allocator.Error!ast.Program {
        const declarations = try self.allocator.alloc(ast.Declaration, program.declarations.len);
        for (program.declarations, 0..) |declaration, i| {
            declarations[i] = try self.cloneDeclaration(declaration);
        }

        return .{ .declarations = declarations };
    }

    fn cloneDeclaration(self: *Self, declaration: ast.Declaration) std.mem.Allocator.Error!ast.Declaration {
        return switch (declaration) {
            .function => |function| .{ .function = try self.cloneFunctionDeclaration(function) },
            .variable => |variable| .{ .variable = try self.cloneVariableDeclaration(variable) },
        };
    }

    fn cloneFunctionDeclaration(self: *Self, function: ast.FunctionDeclaration) std.mem.Allocator.Error!ast.FunctionDeclaration {
        const params = try self.allocator.alloc(ast.FunctionParameter, function.params.len);
        for (function.params, 0..) |param, i| {
            params[i] = .{
                .name = param.name,
                .span = param.span,
                .ty = try self.cloneType(param.ty),
            };
        }

        return .{
            .name = function.name,
            .params = params,
            .body = if (function.body) |body| try self.cloneBlock(body) else null,
            .span = function.span,
            .name_span = function.name_span,
            .storage_class = function.storage_class,
            .return_type = try self.cloneType(function.return_type),
        };
    }

    fn cloneVariableDeclaration(self: *Self, variable: ast.VariableDeclaration) std.mem.Allocator.Error!ast.VariableDeclaration {
        return .{
            .name = variable.name,
            .init = if (variable.init) |init| try self.cloneExpr(init) else null,
            .span = variable.span,
            .storage_class = variable.storage_class,
            .ty = try self.cloneType(variable.ty),
        };
    }

    fn cloneBlock(self: *Self, block: ast.Block) std.mem.Allocator.Error!ast.Block {
        const items = try self.allocator.alloc(ast.BlockItem, block.len);
        for (block, 0..) |item, i| {
            items[i] = try self.cloneBlockItem(item);
        }
        return items;
    }

    fn cloneBlockItem(self: *Self, item: ast.BlockItem) std.mem.Allocator.Error!ast.BlockItem {
        return switch (item) {
            .stmt => |stmt| .{ .stmt = try self.cloneStmt(stmt) },
            .decl => |declaration| .{ .decl = try self.cloneDeclaration(declaration) },
        };
    }

    fn cloneForInit(self: *Self, init: ast.ForInit) std.mem.Allocator.Error!ast.ForInit {
        return switch (init) {
            .decl => |declaration| .{ .decl = try self.cloneVariableDeclaration(declaration) },
            .expr => |expr| .{ .expr = try self.cloneExpr(expr) },
            .none => .none,
        };
    }

    fn cloneSwitch(self: *Self, switch_stmt: *const ast.Switch) std.mem.Allocator.Error!ast.Switch {
        const cases = try self.allocator.alloc(ast.SwitchCase, switch_stmt.cases.len);
        for (switch_stmt.cases, 0..) |case, i| {
            cases[i] = case;
        }

        var cloned = ast.Switch{
            .value = try self.cloneExpr(switch_stmt.value),
            .body = try self.cloneStmt(switch_stmt.body),
            .label = switch_stmt.label,
            .case_set = ast.Switch.CaseSet.init(self.allocator),
            .cases = cases,
            .default_case = switch_stmt.default_case,
        };

        var iterator = switch_stmt.case_set.iterator();
        while (iterator.next()) |entry| {
            try cloned.case_set.put(entry.key_ptr.*, entry.value_ptr.*);
        }

        return cloned;
    }

    fn cloneStmt(self: *Self, stmt: *const ast.Stmt) std.mem.Allocator.Error!*ast.Stmt {
        const cloned = try self.allocator.create(ast.Stmt);
        cloned.* = .{
            .span = stmt.span,
            .tag = switch (stmt.tag) {
                .@"return" => |expr| .{ .@"return" = try self.cloneExpr(expr) },
                .expr => |expr| .{ .expr = try self.cloneExpr(expr) },
                .null => .null,
                .goto => |label| .{ .goto = label },
                .label => |label| .{ .label = .{
                    .name = label.name,
                    .stmt = try self.cloneStmt(label.stmt),
                } },
                .compound => |block| .{ .compound = try self.cloneBlock(block) },
                .@"break" => |label| .{ .@"break" = label },
                .@"continue" => |label| .{ .@"continue" = label },
                .@"while" => |while_stmt| .{ .@"while" = .{
                    .cond = try self.cloneExpr(while_stmt.cond),
                    .body = try self.cloneStmt(while_stmt.body),
                    .label = while_stmt.label,
                } },
                .do_while => |while_stmt| .{ .do_while = .{
                    .cond = try self.cloneExpr(while_stmt.cond),
                    .body = try self.cloneStmt(while_stmt.body),
                    .label = while_stmt.label,
                } },
                .@"for" => |for_stmt| .{ .@"for" = .{
                    .init = try self.cloneForInit(for_stmt.init),
                    .cond = if (for_stmt.cond) |cond| try self.cloneExpr(cond) else null,
                    .post = if (for_stmt.post) |post| try self.cloneExpr(post) else null,
                    .body = try self.cloneStmt(for_stmt.body),
                    .label = for_stmt.label,
                } },
                .@"switch" => |switch_stmt| .{ .@"switch" = try self.cloneSwitch(&switch_stmt) },
                .case => |case| .{ .case = .{
                    .value = case.value,
                    .label = case.label,
                    .header_span = case.header_span,
                    .stmt = try self.cloneStmt(case.stmt),
                } },
                .default_case => |default_case| .{ .default_case = .{
                    .label = default_case.label,
                    .header_span = default_case.header_span,
                    .stmt = try self.cloneStmt(default_case.stmt),
                } },
                .@"if" => |if_stmt| .{ .@"if" = .{
                    .cond = try self.cloneExpr(if_stmt.cond),
                    .if_true = try self.cloneStmt(if_stmt.if_true),
                    .if_false = if (if_stmt.if_false) |if_false| try self.cloneStmt(if_false) else null,
                } },
            },
        };
        return cloned;
    }

    fn cloneExpr(self: *Self, expr: *const ast.Expr) std.mem.Allocator.Error!*ast.Expr {
        const cloned = try self.allocator.create(ast.Expr);
        cloned.* = .{
            .span = expr.span,
            // Expression types are `undefined` until the type-checking stage.
            // Copy them as-is instead of switching on the union tag, which
            // would trap on a parsed-but-not-yet-checked expression.
            .ty = expr.ty,
            .tag = switch (expr.tag) {
                .variable => |identifier| .{ .variable = identifier },
                .literal => |constant| .{ .literal = constant },
                .cast => |cast| .{ .cast = .{
                    .target_type = try self.cloneType(cast.target_type),
                    .expr = try self.cloneExpr(cast.expr),
                } },
                .unary => |unary| .{ .unary = .{
                    .op = unary.op,
                    .expr = try self.cloneExpr(unary.expr),
                } },
                .binary => |binary| .{ .binary = .{
                    .op = binary.op,
                    .lhs = try self.cloneExpr(binary.lhs),
                    .rhs = try self.cloneExpr(binary.rhs),
                } },
                .assignment => |assignment| .{ .assignment = .{
                    .target = try self.cloneExpr(assignment.target),
                    .value = try self.cloneExpr(assignment.value),
                } },
                .prefix => |prefix| .{ .prefix = .{
                    .op = prefix.op,
                    .expr = try self.cloneExpr(prefix.expr),
                } },
                .postfix => |postfix| .{ .postfix = .{
                    .op = postfix.op,
                    .expr = try self.cloneExpr(postfix.expr),
                } },
                .conditional => |conditional| .{ .conditional = .{
                    .cond = try self.cloneExpr(conditional.cond),
                    .if_true = try self.cloneExpr(conditional.if_true),
                    .if_false = try self.cloneExpr(conditional.if_false),
                } },
                .call => |call| .{ .call = .{
                    .name = call.name,
                    .args = try self.cloneExprSlice(call.args),
                } },
            },
        };
        return cloned;
    }

    fn cloneExprSlice(self: *Self, expressions: []*ast.Expr) std.mem.Allocator.Error![]*ast.Expr {
        const cloned = try self.allocator.alloc(*ast.Expr, expressions.len);
        for (expressions, 0..) |expr, i| {
            cloned[i] = try self.cloneExpr(expr);
        }
        return cloned;
    }

    fn cloneType(self: *Self, ty: lib.Type) std.mem.Allocator.Error!lib.Type {
        return switch (ty) {
            .function => |function| .{ .function = try self.cloneFunctionType(function) },
            else => ty,
        };
    }

    fn cloneFunctionType(self: *Self, function: *const lib.types.FunctionType) std.mem.Allocator.Error!*lib.types.FunctionType {
        const parameters = try self.allocator.alloc(lib.Type, function.parameters.len);
        for (function.parameters, 0..) |parameter, i| {
            parameters[i] = try self.cloneType(parameter);
        }

        const cloned = try self.allocator.create(lib.types.FunctionType);
        cloned.* = .{
            .parameters = parameters,
            .defined = function.defined,
            .return_type = try self.cloneType(function.return_type),
        };
        return cloned;
    }
};
