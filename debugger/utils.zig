///////////////////////////////////////////////////////////////////////////////
//                              AI written code                              //
///////////////////////////////////////////////////////////////////////////////

const lib = @import("cc2");
const std = @import("std");
const Io = std.Io;
const ast = lib.ast;

pub fn cloneProgram(program: *const ast.Program, allocator: std.mem.Allocator) std.mem.Allocator.Error!ast.Program {
    var cloner = ProgramCloner9000{
        .allocator = allocator,
        .stmt_map = .empty,
        .expr_map = .empty,
    };
    defer cloner.deinit();
    return cloner.cloneProgram(program);
}

const ProgramCloner9000 = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    stmt_map: std.AutoHashMapUnmanaged(*const ast.Stmt, *ast.Stmt),
    expr_map: std.AutoHashMapUnmanaged(*const ast.Expr, *ast.Expr),

    fn deinit(self: *Self) void {
        self.stmt_map.deinit(self.allocator);
        self.expr_map.deinit(self.allocator);
    }

    fn cloneProgram(self: *Self, program: *const ast.Program) std.mem.Allocator.Error!ast.Program {
        var declarations = std.ArrayList(ast.Declaration).empty;
        for (program.declarations.items) |declaration| {
            try declarations.append(self.allocator, try self.cloneDeclaration(declaration));
        }

        return .{
            .declarations = declarations,
            .builtin_instantiations = .{
                .map = try program.builtin_instantiations.map.cloneWithAllocator(self.allocator),
            },
        };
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
        var cloned = ast.Switch{
            .value = try self.cloneExpr(switch_stmt.value),
            .body = try self.cloneStmt(switch_stmt.body),
            .label = switch_stmt.label,
            .case_set = ast.Switch.CaseSet.init(self.allocator),
            .cases = try switch_stmt.cases.clone(self.allocator),
            .default_case = switch_stmt.default_case,
        };

        var iterator = switch_stmt.case_set.iterator();
        while (iterator.next()) |entry| {
            try cloned.case_set.put(entry.key_ptr.*, entry.value_ptr.*);
        }

        return cloned;
    }

    fn cloneStmt(self: *Self, stmt: *const ast.Stmt) std.mem.Allocator.Error!*ast.Stmt {
        if (self.stmt_map.get(stmt)) |cloned| return cloned;

        const cloned = try self.allocator.create(ast.Stmt);
        try self.stmt_map.put(self.allocator, stmt, cloned);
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
        if (self.expr_map.get(expr)) |cloned| return cloned;

        const cloned = try self.allocator.create(ast.Expr);
        try self.expr_map.put(self.allocator, expr, cloned);
        cloned.* = .{
            .span = expr.span,
            .ty = expr.ty,
            .tag = switch (expr.tag) {
                .variable => |identifier| .{ .variable = identifier },
                .literal => |constant| .{ .literal = constant },
                .cast => |cast| .{ .cast = .{
                    .target_type = try self.cloneType(cast.target_type),
                    .expr = try self.cloneExpr(cast.expr),
                } },
                .deref => |inner| .{ .deref = try self.cloneExpr(inner) },
                .addr_of => |inner| .{ .addr_of = try self.cloneExpr(inner) },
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
                    .target = try self.cloneExpr(prefix.target),
                } },
                .postfix => |postfix| .{ .postfix = .{
                    .op = postfix.op,
                    .target = try self.cloneExpr(postfix.target),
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
                .builtin => |builtin| .{ .builtin = .{
                    .builtin = builtin.builtin,
                    .args = try self.cloneExprSlice(builtin.args),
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

pub fn cloneTackyProgram(program: *const lib.tacky.Program, allocator: std.mem.Allocator) std.mem.Allocator.Error!lib.tacky.Program {
    var declarations = std.ArrayList(lib.tacky.TopLevel).empty;
    try declarations.ensureTotalCapacity(allocator, program.declarations.items.len);

    for (program.declarations.items) |declaration| {
        const cloned: lib.tacky.TopLevel = switch (declaration) {
            .function => |function| blk: {
                const params = try allocator.dupe(lib.ast.FunctionParameter, function.params);
                var body = std.ArrayList(lib.tacky.Instruction).empty;
                try body.ensureTotalCapacity(allocator, function.body.items.len);
                for (function.body.items) |instruction| {
                    try body.append(allocator, try cloneTackyInstruction(instruction, allocator));
                }

                break :blk .{ .function = .{
                    .name = function.name,
                    .params = params,
                    .body = body,
                    .global = function.global,
                } };
            },
            .variable => |variable| .{ .variable = .{
                .name = variable.name,
                .global = variable.global,
                .init = variable.init,
                .ty = variable.ty,
            } },
        };
        declarations.appendAssumeCapacity(cloned);
    }

    return .{ .declarations = declarations };
}

fn cloneTackyInstruction(instruction: lib.tacky.Instruction, allocator: std.mem.Allocator) std.mem.Allocator.Error!lib.tacky.Instruction {
    const tag: lib.tacky.Instruction.Tag = switch (instruction.tag) {
        .ret => |value| .{ .ret = value },
        .unary => |unary| .{ .unary = .{
            .op = unary.op,
            .src = unary.src,
            .dst = unary.dst,
        } },
        .binary => |binary| .{ .binary = .{
            .op = binary.op,
            .lhs = binary.lhs,
            .rhs = binary.rhs,
            .dst = binary.dst,
        } },
        .copy => |src_dst| .{ .copy = src_dst },
        .jmp => |target| .{ .jmp = target },
        .jz => |jump| .{ .jz = .{
            .cond = jump.cond,
            .target = jump.target,
        } },
        .jnz => |jump| .{ .jnz = .{
            .cond = jump.cond,
            .target = jump.target,
        } },
        .label => |label| .{ .label = label },
        .comment => |comment| .{ .comment = comment },
        .call => |call| .{ .call = .{
            .name = call.name,
            .args = try allocator.dupe(lib.tacky.Value, call.args),
            .dst = call.dst,
        } },
        .sign_extend => |src_dst| .{ .sign_extend = src_dst },
        .truncate => |src_dst| .{ .truncate = src_dst },
        .zero_extend => |src_dst| .{ .zero_extend = src_dst },
        .convert => |src_dst| .{ .convert = src_dst },
        .get_addr => |src_dst| .{ .get_addr = src_dst },
        .load => |src_dst| .{ .load = src_dst },
        .store => |src_dst| .{ .store = src_dst },
    };

    return .{ .tag = tag, .span = instruction.span };
}

pub fn cloneAssemblyProgram(program: *const lib.assembly.Program, allocator: std.mem.Allocator) std.mem.Allocator.Error!lib.assembly.Program {
    var functions = std.ArrayList(lib.assembly.Function).empty;
    try functions.ensureTotalCapacity(allocator, program.functions.items.len);

    for (program.functions.items) |function| {
        const instructions = try function.instructions.clone(allocator);
        functions.appendAssumeCapacity(.{
            .name = function.name,
            .instructions = instructions,
            .global = function.global,
        });
    }

    return .{
        .constants = try program.constants.cloneWithAllocator(allocator),
        .functions = functions,
        .variables = try program.variables.clone(allocator),
    };
}

// Kept as aliases for the shorter names used by some callers.
pub const cloneTacky = cloneTackyProgram;
pub const cloneAssembly = cloneAssemblyProgram;

pub const hl_keyword: []const u8 = "#7788AA";
pub const hl_operator: []const u8 = "#7A7A7A";
pub const hl_type: []const u8 = "#679F68";
pub const hl_string: []const u8 = "#708090";
pub const hl_directive: []const u8 = "#6987C5";
pub const hl_ident: []const u8 = "#CCCCCC";
pub const hl_literal: []const u8 = "#AAAAAA";
pub const hl_highlight: []const u8 = "#FFD866";
pub const hl_instruction: []const u8 = "#7788AA";
pub const hl_comment: []const u8 = "#3A3A3A";

pub const Element = union(enum) {
    token: Token,
    space: usize,
    newlines: usize,
};

pub const TokenData = struct { key: []const u8, value: []const u8 };

pub const Token = struct {
    text: []const u8,
    color: []const u8,
    span: ?lib.Span,
    data: ?[]const TokenData,
};

fn tokenColor(token: lib.Token) []const u8 {
    return switch (token.tag) {
        .@"return", .@"if", .@"else", .goto, .do, .@"while", .@"for", .@"switch", .case, .default, .@"break", .@"continue", .static, .@"extern" => hl_keyword,
        .open_paren, .close_paren, .open_brace, .close_brace, .semicolon, .tilde, .hyphen, .add, .asterisk, .slash, .percent, .ampersand, .caret, .pipe, .lshift, .rshift, .bang, .ampersand_ampersand, .pipe_pipe, .equal_equal, .bang_equal, .less_than, .less_equal, .greater_than, .greater_equal, .question_mark, .colon, .comma, .equal, .add_equal, .sub_equal, .mul_equal, .div_equal, .rem_equal, .bit_and_equal, .bit_xor_equal, .bit_or_equal, .lshift_equal, .rshift_equal, .increment, .decrement => hl_operator,
        .int, .long, .void, .float, .double, .signed, .unsigned => hl_type,
        .literal, .inf_float, .inf_double, .nan_float, .nan_double => hl_literal,
        .string => hl_string,
        .directive => hl_directive,
        .ident => hl_ident,
    };
}

fn tokenText(token: lib.Token, state: *const lib.State, arena: std.mem.Allocator) ![]const u8 {
    if (!token.span.source.is_generated) {
        if (state.files.get(token.span.source.file_id)) |file| {
            const start_u = @min(token.span.start, @as(u64, @intCast(file.source.len)));
            const end_u = @min(token.span.end, @as(u64, @intCast(file.source.len)));
            const start: usize = @intCast(start_u);
            const end: usize = @intCast(end_u);
            if (start <= end) return file.source[start..end];
        }
    }

    return switch (token.tag) {
        .ident => |identifier| identifier.str,
        .literal => |constant| formatConstant(constant, arena),
        .string => |string| std.fmt.allocPrint(arena, "\"{s}\"", .{string}),
        .directive => |directive| std.fmt.allocPrint(arena, "#{s}{s}", .{ directive.name.str, directive.arguements }),
        .int => "int",
        .long => "long",
        .void => "void",
        .float => "float",
        .double => "double",
        .signed => "signed",
        .unsigned => "unsigned",
        .inf_float => "Inf_float",
        .inf_double => "Inf_double",
        .nan_float => "NaN_float",
        .nan_double => "NaN_double",
        .@"return" => "return",
        .@"if" => "if",
        .@"else" => "else",
        .goto => "goto",
        .do => "do",
        .@"while" => "while",
        .@"for" => "for",
        .@"switch" => "switch",
        .case => "case",
        .default => "default",
        .@"break" => "break",
        .@"continue" => "continue",
        .static => "static",
        .@"extern" => "extern",
        .open_paren => "(",
        .close_paren => ")",
        .open_brace => "{",
        .close_brace => "}",
        .semicolon => ";",
        .tilde => "~",
        .hyphen => "-",
        .add => "+",
        .asterisk => "*",
        .slash => "/",
        .percent => "%",
        .ampersand => "&",
        .caret => "^",
        .pipe => "|",
        .lshift => "<<",
        .rshift => ">>",
        .bang => "!",
        .ampersand_ampersand => "&&",
        .pipe_pipe => "||",
        .equal_equal => "==",
        .bang_equal => "!=",
        .less_than => "<",
        .less_equal => "<=",
        .greater_than => ">",
        .greater_equal => ">=",
        .question_mark => "?",
        .colon => ":",
        .comma => ",",
        .equal => "=",
        .add_equal => "+=",
        .sub_equal => "-=",
        .mul_equal => "*=",
        .div_equal => "/=",
        .rem_equal => "%=",
        .bit_and_equal => "&=",
        .bit_xor_equal => "^=",
        .bit_or_equal => "|=",
        .lshift_equal => "<<=",
        .rshift_equal => ">>=",
        .increment => "++",
        .decrement => "--",
    };
}

fn formatConstant(constant: lib.Constant, arena: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
    var allocating = std.Io.Writer.Allocating.init(arena);
    constant.fmt(&allocating.writer) catch return error.OutOfMemory;
    return allocating.toOwnedSlice() catch return error.OutOfMemory;
}

fn tokenData(token: lib.Token, arena: std.mem.Allocator) ![]const TokenData {
    var data = std.ArrayList(TokenData).empty;
    try data.append(arena, .{ .key = "tag", .value = @tagName(token.tag) });
    switch (token.tag) {
        .ident => |identifier| try data.append(arena, .{ .key = "name", .value = identifier.str }),
        .literal => |constant| try data.append(arena, .{ .key = "value", .value = try formatConstant(constant, arena) }),
        .string => |string| try data.append(arena, .{ .key = "value", .value = string }),
        .directive => |directive| {
            try data.append(arena, .{ .key = "name", .value = directive.name.str });
            try data.append(arena, .{ .key = "args", .value = directive.arguements });
        },
        else => {},
    }
    return data.toOwnedSlice(arena);
}

fn appendGap(elements: *std.ArrayList(Element), gap: []const u8, arena: std.mem.Allocator) !void {
    var i: usize = 0;
    while (i < gap.len) {
        if (gap[i] == '\r' or gap[i] == '\n') {
            var count: usize = 0;
            while (i < gap.len) {
                if (gap[i] == '\r') {
                    i += 1;
                } else if (gap[i] == '\n') {
                    count += 1;
                    i += 1;
                } else {
                    break;
                }
            }
            if (count != 0) try elements.append(arena, .{ .newlines = count });
        } else {
            var count: usize = 0;
            while (i < gap.len and gap[i] != '\r' and gap[i] != '\n') : (i += 1) {
                count += if (gap[i] == '\t') 4 else 1;
            }
            if (count != 0) try elements.append(arena, .{ .space = count });
        }
    }
}

pub fn formatFile(file: *lib.File, arena: std.mem.Allocator) ![]const Element {
    var elements = std.ArrayList(Element).empty;
    const source = file.source;
    var line_start: usize = 0;
    var i: usize = 0;

    while (i < source.len) {
        if (source[i] == '\r' or source[i] == '\n') {
            try elements.append(arena, .{ .token = .{
                .text = source[line_start..i],
                .color = hl_ident,
                .span = .{ .source = .file(file.id), .start = @intCast(line_start), .end = @intCast(i) },
                .data = null,
            } });
            if (source[i] == '\r' and i + 1 < source.len and source[i + 1] == '\n') {
                i += 2;
            } else {
                i += 1;
            }
            try elements.append(arena, .{ .newlines = 1 });
            line_start = i;
        } else {
            i += 1;
        }
    }

    if (line_start < source.len or elements.items.len == 0) {
        try elements.append(arena, .{ .token = .{
            .text = source[line_start..],
            .color = hl_ident,
            .span = .{ .source = .file(file.id), .start = @intCast(line_start), .end = @intCast(source.len) },
            .data = null,
        } });
    }

    return elements.toOwnedSlice(arena);
}

pub fn formatTokens(tokens: []const lib.Token, state: *const lib.State, arena: std.mem.Allocator) ![]const Element {
    var elements = std.ArrayList(Element).empty;
    var last_file: ?lib.FileId = null;
    var last_end: usize = 0;

    for (tokens) |token| {
        if (!token.span.source.is_generated) {
            const file_id = token.span.source.file_id;
            if (last_file == null or last_file.?.raw != file_id.raw) {
                if (elements.items.len != 0) try elements.append(arena, .{ .newlines = 1 });
                last_file = file_id;
                last_end = 0;
            }

            if (state.files.get(file_id)) |file| {
                const start_u = @min(token.span.start, @as(u64, @intCast(file.source.len)));
                const end_u = @min(token.span.end, @as(u64, @intCast(file.source.len)));
                const start: usize = @intCast(start_u);
                const end: usize = @intCast(end_u);
                if (last_end <= start) {
                    try appendGap(&elements, file.source[last_end..start], arena);
                    last_end = end;
                }
            }
        } else {
            if (elements.items.len != 0) try elements.append(arena, .{ .space = 1 });
            last_file = null;
        }

        const text = try tokenText(token, state, arena);
        const data = try tokenData(token, arena);
        try elements.append(arena, .{ .token = .{
            .text = text,
            .color = tokenColor(token),
            .span = token.span,
            .data = data,
        } });
    }

    return elements.toOwnedSlice(arena);
}

fn typeName(ty: lib.Type, arena: std.mem.Allocator) ![]const u8 {
    return switch (ty) {
        .int => "int",
        .long => "long",
        .uint => "uint",
        .ulong => "ulong",
        .float => "float",
        .double => "double",
        .pointer => |pointee| try std.fmt.allocPrint(arena, "*{s}", .{try typeName(pointee.*, arena)}),
        .function => "function",
    };
}

fn literalData(arena: std.mem.Allocator, constant: lib.Constant, list: *std.ArrayList(TokenData), type_override: ?[]const u8) !void {
    try list.append(arena, .{ .key = "type", .value = type_override orelse @tagName(std.meta.activeTag(constant)) });

    switch (constant) {
        .int => |value| {
            const bits: u32 = @bitCast(value);
            try list.append(arena, .{ .key = "value", .value = try std.fmt.allocPrint(arena, "{d}", .{value}) });
            try list.append(arena, .{ .key = "binary", .value = try std.fmt.allocPrint(arena, "0b{b:0>32}", .{bits}) });
            try list.append(arena, .{ .key = "octal", .value = try std.fmt.allocPrint(arena, "0o{o:0>11}", .{bits}) });
            try list.append(arena, .{ .key = "hex", .value = try std.fmt.allocPrint(arena, "0x{x:0>8}", .{bits}) });
        },
        .uint => |value| {
            try list.append(arena, .{ .key = "value", .value = try std.fmt.allocPrint(arena, "{d}", .{value}) });
            try list.append(arena, .{ .key = "binary", .value = try std.fmt.allocPrint(arena, "0b{b:0>32}", .{value}) });
            try list.append(arena, .{ .key = "octal", .value = try std.fmt.allocPrint(arena, "0o{o:0>11}", .{value}) });
            try list.append(arena, .{ .key = "hex", .value = try std.fmt.allocPrint(arena, "0x{x:0>8}", .{value}) });
        },
        .long => |value| {
            const bits: u64 = @bitCast(value);
            try list.append(arena, .{ .key = "value", .value = try std.fmt.allocPrint(arena, "{d}", .{value}) });
            try list.append(arena, .{ .key = "binary", .value = try std.fmt.allocPrint(arena, "0b{b:0>64}", .{bits}) });
            try list.append(arena, .{ .key = "octal", .value = try std.fmt.allocPrint(arena, "0o{o:0>22}", .{bits}) });
            try list.append(arena, .{ .key = "hex", .value = try std.fmt.allocPrint(arena, "0x{x:0>16}", .{bits}) });
        },
        .ulong => |value| {
            try list.append(arena, .{ .key = "value", .value = try std.fmt.allocPrint(arena, "{d}", .{value}) });
            try list.append(arena, .{ .key = "binary", .value = try std.fmt.allocPrint(arena, "0b{b:0>64}", .{value}) });
            try list.append(arena, .{ .key = "octal", .value = try std.fmt.allocPrint(arena, "0o{o:0>22}", .{value}) });
            try list.append(arena, .{ .key = "hex", .value = try std.fmt.allocPrint(arena, "0x{x:0>16}", .{value}) });
        },
        .float => |value| {
            const bits: u32 = @bitCast(value);
            try list.append(arena, .{ .key = "value", .value = try std.fmt.allocPrint(arena, "{d}", .{value}) });
            try list.append(arena, .{ .key = "binary", .value = try std.fmt.allocPrint(arena, "0b{b:0>32}", .{bits}) });
            try list.append(arena, .{ .key = "hex", .value = try std.fmt.allocPrint(arena, "0x{x:0>8}", .{bits}) });
        },
        .double => |value| {
            const bits: u64 = @bitCast(value);
            try list.append(arena, .{ .key = "value", .value = try std.fmt.allocPrint(arena, "{d}", .{value}) });
            try list.append(arena, .{ .key = "binary", .value = try std.fmt.allocPrint(arena, "0b{b:0>64}", .{bits}) });
            try list.append(arena, .{ .key = "hex", .value = try std.fmt.allocPrint(arena, "0x{x:0>16}", .{bits}) });
        },
    }
}

const Builder = struct {
    arena: std.mem.Allocator,
    state: *const lib.State,
    include_types: bool = false,
    elements: std.ArrayList(Element) = .empty,

    fn init(arena: std.mem.Allocator, state: *const lib.State) Builder {
        return .{ .arena = arena, .state = state };
    }

    fn finish(self: *Builder) ![]const Element {
        return self.elements.toOwnedSlice(self.arena);
    }

    fn space(self: *Builder, count: usize) !void {
        if (count != 0) try self.elements.append(self.arena, .{ .space = count });
    }

    fn newline(self: *Builder, count: usize) !void {
        if (count != 0) try self.elements.append(self.arena, .{ .newlines = count });
    }

    fn indent(self: *Builder, level: usize) !void {
        try self.space(level * 4);
    }

    fn token(self: *Builder, text: []const u8, color: []const u8, span: ?lib.Span, data: ?[]const TokenData) !void {
        try self.elements.append(self.arena, .{ .token = .{
            .text = text,
            .color = color,
            .span = span,
            .data = data,
        } });
    }

    fn tokenWithSpan(
        self: *Builder,
        text: []const u8,
        color: []const u8,
        span: ?lib.Span,
        kind: ?[]const u8,
        extras: []const TokenData,
    ) !void {
        try self.typedTokenWithSpan(text, color, span, kind, null, extras);
    }

    fn typedTokenWithSpan(
        self: *Builder,
        text: []const u8,
        color: []const u8,
        span: ?lib.Span,
        kind: ?[]const u8,
        ty: ?lib.Type,
        extras: []const TokenData,
    ) !void {
        var data = std.ArrayList(TokenData).empty;
        if (kind) |k| try data.append(self.arena, .{ .key = "kind", .value = k });
        if (ty) |t| try data.append(self.arena, .{ .key = "type", .value = try typeName(t, self.arena) });
        try data.appendSlice(self.arena, extras);

        if (data.items.len == 0) {
            try self.token(text, color, span, null);
        } else {
            try self.token(text, color, span, try data.toOwnedSlice(self.arena));
        }
    }

    fn exprType(self: *Builder, expr: *const lib.ast.Expr) ?lib.Type {
        return if (self.include_types) expr.ty else null;
    }

    fn exprSimple(self: *Builder, text: []const u8, color: []const u8, expr: *const lib.ast.Expr, kind: ?[]const u8) !void {
        try self.typedTokenWithSpan(text, color, expr.span, kind, self.exprType(expr), &.{});
    }

    fn exprTokenWithSpan(
        self: *Builder,
        text: []const u8,
        color: []const u8,
        expr: *const lib.ast.Expr,
        kind: ?[]const u8,
        extras: []const TokenData,
    ) !void {
        try self.typedTokenWithSpan(text, color, expr.span, kind, self.exprType(expr), extras);
    }

    fn simple(self: *Builder, text: []const u8, color: []const u8, span: ?lib.Span, kind: ?[]const u8) !void {
        try self.tokenWithSpan(text, color, span, kind, &.{});
    }

    fn literal(self: *Builder, constant: lib.Constant, text: []const u8, span: ?lib.Span, kind: []const u8, ty: ?lib.Type) !void {
        var extras = std.ArrayList(TokenData).empty;
        try literalData(self.arena, constant, &extras, if (ty) |t| try typeName(t, self.arena) else null);
        try self.tokenWithSpan(text, hl_literal, span, kind, extras.items);
    }
};

fn astUnaryOpName(op: lib.ast.UnaryOperator) []const u8 {
    return switch (op) {
        .bitwise_not => "~",
        .negate => "-",
        .not => "!",
    };
}

fn astBinaryOpName(op: lib.ast.BinaryOperator) []const u8 {
    return switch (op) {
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
    };
}

fn astIncDecName(op: lib.ast.IncDec) []const u8 {
    return switch (op) {
        .increment => "++",
        .decrement => "--",
    };
}

fn emitAstType(b: *Builder, ty: lib.Type, span: ?lib.Span) !void {
    try b.simple(try typeName(ty, b.arena), hl_type, span, "type");
}

fn emitAstIdent(b: *Builder, identifier: lib.Identifier, span: ?lib.Span, kind: []const u8) !void {
    try b.simple(identifier.str, hl_ident, span, kind);
}

fn emitAstStorage(b: *Builder, storage_class: lib.types.StorageClass, span: lib.Span) !void {
    switch (storage_class) {
        .static => {
            try b.simple("static", hl_keyword, span, "storage_class");
            try b.space(1);
        },
        .@"extern" => {
            try b.simple("extern", hl_keyword, span, "storage_class");
            try b.space(1);
        },
        .none => {},
    }
}

fn emitAstExpr(b: *Builder, expr: *const lib.ast.Expr) std.mem.Allocator.Error!void {
    switch (expr.tag) {
        .variable => |identifier| {
            try b.exprSimple(identifier.str, hl_ident, expr, "variable");
        },
        .literal => |constant| {
            const text = try formatConstant(constant, b.arena);
            try b.literal(constant, text, expr.span, "literal", b.exprType(expr));
        },
        .cast => |cast| {
            try b.exprSimple("(", hl_operator, expr, "cast");
            try emitAstExpr(b, cast.expr);
            try b.exprSimple(")", hl_operator, expr, "cast");
            try b.space(1);
            try b.exprSimple("as", hl_keyword, expr, "cast");
            try b.space(1);
            try emitAstType(b, cast.target_type, expr.span);
        },
        .deref => |inner| {
            try b.exprSimple("*", hl_operator, expr, "deref");
            try emitAstExpr(b, inner);
        },
        .addr_of => |inner| {
            try b.exprSimple("&", hl_operator, expr, "addr_of");
            try emitAstExpr(b, inner);
        },
        .unary => |unary| {
            try b.exprSimple("(", hl_operator, expr, "unary");
            try b.exprTokenWithSpan(astUnaryOpName(unary.op), hl_operator, expr, "unary", &.{});
            try emitAstExpr(b, unary.expr);
            try b.exprSimple(")", hl_operator, expr, "unary");
        },
        .binary => |binary| {
            try b.exprSimple("(", hl_operator, expr, "binary");
            try emitAstExpr(b, binary.lhs);
            try b.space(1);
            const extras = [_]TokenData{
                .{ .key = "operator", .value = binary.op.name() },
            };
            try b.exprTokenWithSpan(astBinaryOpName(binary.op), hl_operator, expr, "binary", &extras);
            try b.space(1);
            try emitAstExpr(b, binary.rhs);
            try b.exprSimple(")", hl_operator, expr, "binary");
        },
        .assignment => |assignment| {
            try emitAstExpr(b, assignment.target);
            try b.space(1);
            try b.exprSimple("=", hl_operator, expr, "assignment");
            try b.space(1);
            try emitAstExpr(b, assignment.value);
        },
        .prefix => |prefix| {
            try b.exprTokenWithSpan(astIncDecName(prefix.op), hl_operator, expr, "prefix", &.{});
            try b.exprSimple("(", hl_operator, expr, "prefix");
            try emitAstExpr(b, prefix.target);
            try b.exprSimple(")", hl_operator, expr, "prefix");
        },
        .postfix => |postfix| {
            try b.exprSimple("(", hl_operator, expr, "postfix");
            try emitAstExpr(b, postfix.target);
            try b.exprSimple(")", hl_operator, expr, "postfix");
            try b.exprTokenWithSpan(astIncDecName(postfix.op), hl_operator, expr, "postfix", &.{});
        },
        .conditional => |conditional| {
            try b.exprSimple("(", hl_operator, expr, "conditional");
            try emitAstExpr(b, conditional.cond);
            try b.space(1);
            try b.exprSimple("?", hl_operator, expr, "conditional");
            try b.space(1);
            try emitAstExpr(b, conditional.if_true);
            try b.space(1);
            try b.exprSimple(":", hl_operator, expr, "conditional");
            try b.space(1);
            try emitAstExpr(b, conditional.if_false);
            try b.exprSimple(")", hl_operator, expr, "conditional");
        },
        .call => |call| {
            try b.exprSimple(call.name.str, hl_ident, expr, "call");
            try b.exprSimple("(", hl_operator, expr, "call");
            for (call.args, 0..) |arg, i| {
                if (i != 0) {
                    try b.exprSimple(",", hl_operator, expr, "call");
                    try b.space(1);
                }
                try emitAstExpr(b, arg);
            }
            try b.exprSimple(")", hl_operator, expr, "call");
        },
        .builtin => |builtin| {
            const name = try std.fmt.allocPrint(b.arena, "__builtin_{s}", .{@tagName(builtin.builtin)});
            try b.exprSimple(name, hl_instruction, expr, "builtin");
            try b.exprSimple("(", hl_operator, expr, "builtin");
            for (builtin.args, 0..) |arg, i| {
                if (i != 0) {
                    try b.exprSimple(",", hl_operator, expr, "builtin");
                    try b.space(1);
                }
                try emitAstExpr(b, arg);
            }
            try b.exprSimple(")", hl_operator, expr, "builtin");
        },
    }
}

fn emitAstVariableDeclaration(b: *Builder, declaration: lib.ast.VariableDeclaration, indentation: usize, semicolon: bool) std.mem.Allocator.Error!void {
    const span = declaration.span;
    try b.indent(indentation);
    try emitAstStorage(b, declaration.storage_class, span);
    try emitAstType(b, declaration.ty, span);
    try b.space(1);
    try emitAstIdent(b, declaration.name, span, "variable_declaration");
    if (declaration.init) |init| {
        try b.space(1);
        try b.simple("=", hl_operator, span, "initializer");
        try b.space(1);
        try emitAstExpr(b, init);
    }
    if (semicolon) {
        try b.simple(";", hl_operator, span, "variable_declaration");
    }
}

fn emitAstFunctionParam(b: *Builder, param: lib.ast.FunctionParameter) std.mem.Allocator.Error!void {
    try emitAstType(b, param.ty, param.span);
    try b.space(1);
    try emitAstIdent(b, param.name, param.span, "parameter");
}

fn emitAstBlock(b: *Builder, block: lib.ast.Block, span: lib.Span, indentation: usize) std.mem.Allocator.Error!void {
    try b.simple("{", hl_operator, span, "block");
    try b.newline(1);
    for (block) |item| {
        try emitAstBlockItem(b, item, indentation + 1);
    }
    try b.indent(indentation);
    try b.simple("}", hl_operator, span, "block");
}

fn emitAstBlockItem(b: *Builder, item: lib.ast.BlockItem, indentation: usize) std.mem.Allocator.Error!void {
    switch (item) {
        .stmt => |stmt| try emitAstStmt(b, stmt, indentation),
        .decl => |declaration| switch (declaration) {
            .variable => |variable| {
                try emitAstVariableDeclaration(b, variable, indentation, true);
                try b.newline(1);
            },
            .function => |function| try emitAstFunction(b, function, indentation),
        },
    }
}

fn emitAstFunction(b: *Builder, function: lib.ast.FunctionDeclaration, indentation: usize) std.mem.Allocator.Error!void {
    try b.indent(indentation);
    try emitAstStorage(b, function.storage_class, function.span);
    try emitAstType(b, function.return_type, function.span);
    try b.space(1);
    try emitAstIdent(b, function.name, function.name_span, "function");
    try b.simple("(", hl_operator, function.name_span, "function");
    for (function.params, 0..) |param, i| {
        if (i != 0) {
            try b.simple(",", hl_operator, function.name_span, "function");
            try b.space(1);
        }
        try emitAstFunctionParam(b, param);
    }
    try b.simple(")", hl_operator, function.name_span, "function");
    if (function.body) |body| {
        try b.space(1);
        try emitAstBlock(b, body, function.span, indentation);
        try b.newline(1);
    } else {
        try b.simple(";", hl_operator, function.name_span, "function");
        try b.newline(1);
    }
}

fn emitAstDeclaration(b: *Builder, declaration: lib.ast.Declaration, indentation: usize) std.mem.Allocator.Error!void {
    switch (declaration) {
        .function => |function| try emitAstFunction(b, function, indentation),
        .variable => |variable| {
            try emitAstVariableDeclaration(b, variable, indentation, true);
            try b.newline(1);
        },
    }
}

fn emitAstExprWithLabel(b: *Builder, identifier: lib.Identifier, span: lib.Span) !void {
    try emitAstIdent(b, identifier, span, "label");
}

fn emitAstStmt(b: *Builder, stmt: *const lib.ast.Stmt, indentation: usize) std.mem.Allocator.Error!void {
    const span = stmt.span;
    switch (stmt.tag) {
        .@"return" => |expr| {
            try b.indent(indentation);
            try b.simple("return", hl_keyword, span, "return");
            try b.space(1);
            try emitAstExpr(b, expr);
            try b.simple(";", hl_operator, span, "return");
            try b.newline(1);
        },
        .expr => |expr| {
            try b.indent(indentation);
            try emitAstExpr(b, expr);
            try b.simple(";", hl_operator, span, "expression_statement");
            try b.newline(1);
        },
        .null => {
            try b.indent(indentation);
            try b.simple(";", hl_operator, span, "null_statement");
            try b.newline(1);
        },
        .goto => |label| {
            try b.indent(indentation);
            try b.simple("goto", hl_keyword, span, "goto");
            try b.space(1);
            try emitAstExprWithLabel(b, label, span);
            try b.simple(";", hl_operator, span, "goto");
            try b.newline(1);
        },
        .label => |label| {
            try b.indent(indentation);
            try emitAstIdent(b, label.name, span, "label");
            try b.simple(":", hl_operator, span, "label");
            try b.newline(1);
            try emitAstStmt(b, label.stmt, indentation);
        },
        .compound => |block| {
            try b.indent(indentation);
            try emitAstBlock(b, block, span, indentation);
            try b.newline(1);
        },
        .@"break" => |label| {
            try b.indent(indentation);
            try b.simple("break", hl_keyword, span, "break");
            if (label) |l| {
                try b.space(1);
                try emitAstExprWithLabel(b, l, span);
            }
            try b.simple(";", hl_operator, span, "break");
            try b.newline(1);
        },
        .@"continue" => |label| {
            try b.indent(indentation);
            try b.simple("continue", hl_keyword, span, "continue");
            if (label) |l| {
                try b.space(1);
                try emitAstExprWithLabel(b, l, span);
            }
            try b.simple(";", hl_operator, span, "continue");
            try b.newline(1);
        },
        .@"while" => |while_stmt| {
            try b.indent(indentation);
            try b.simple("while", hl_keyword, span, "while");
            try b.space(1);
            try b.simple("(", hl_operator, span, "while");
            try emitAstExpr(b, while_stmt.cond);
            try b.simple(")", hl_operator, span, "while");
            try b.space(1);
            try b.simple("[", hl_operator, span, "while");
            try emitAstExprWithLabel(b, while_stmt.label, span);
            try b.simple("]", hl_operator, span, "while");
            try b.newline(1);
            try emitAstStmt(b, while_stmt.body, indentation);
        },
        .do_while => |while_stmt| {
            try b.indent(indentation);
            try b.simple("do", hl_keyword, span, "do_while");
            try b.space(1);
            try b.simple("[", hl_operator, span, "do_while");
            try emitAstExprWithLabel(b, while_stmt.label, span);
            try b.simple("]", hl_operator, span, "do_while");
            try b.newline(1);
            try emitAstStmt(b, while_stmt.body, indentation);
            try b.indent(indentation);
            try b.simple("while", hl_keyword, span, "do_while");
            try b.space(1);
            try b.simple("(", hl_operator, span, "do_while");
            try emitAstExpr(b, while_stmt.cond);
            try b.simple(")", hl_operator, span, "do_while");
            try b.simple(";", hl_operator, span, "do_while");
            try b.newline(1);
        },
        .@"for" => |for_stmt| {
            try b.indent(indentation);
            try b.simple("for", hl_keyword, span, "for");
            try b.space(1);
            try b.simple("(", hl_operator, span, "for");
            switch (for_stmt.init) {
                .decl => |declaration| try emitAstVariableDeclaration(b, declaration, 0, false),
                .expr => |expr| try emitAstExpr(b, expr),
                .none => {},
            }
            try b.simple(";", hl_operator, span, "for");
            try b.space(1);
            if (for_stmt.cond) |cond| try emitAstExpr(b, cond);
            try b.simple(";", hl_operator, span, "for");
            try b.space(1);
            if (for_stmt.post) |post| try emitAstExpr(b, post);
            try b.simple(")", hl_operator, span, "for");
            try b.space(1);
            try b.simple("[", hl_operator, span, "for");
            try emitAstExprWithLabel(b, for_stmt.label, span);
            try b.simple("]", hl_operator, span, "for");
            try b.newline(1);
            try emitAstStmt(b, for_stmt.body, indentation);
        },
        .@"switch" => |switch_stmt| {
            try b.indent(indentation);
            try b.simple("switch", hl_keyword, span, "switch");
            try b.space(1);
            try b.simple("(", hl_operator, span, "switch");
            try emitAstExpr(b, switch_stmt.value);
            try b.simple(")", hl_operator, span, "switch");
            try b.space(1);
            try b.simple("[", hl_operator, span, "switch");
            try emitAstExprWithLabel(b, switch_stmt.label, span);
            try b.simple("]", hl_operator, span, "switch");
            try b.newline(1);
            try emitAstStmt(b, switch_stmt.body, indentation);
        },
        .case => |case| {
            try b.indent(indentation);
            try b.simple("case", hl_keyword, span, "case");
            try b.space(1);
            const text = try formatConstant(case.value, b.arena);
            try b.literal(case.value, text, case.header_span, "case_value", null);
            try b.space(1);
            try emitAstExprWithLabel(b, case.label, case.header_span);
            try b.simple(":", hl_operator, case.header_span, "case");
            try b.newline(1);
            try emitAstStmt(b, case.stmt, indentation + 1);
        },
        .default_case => |default_case| {
            try b.indent(indentation);
            try b.simple("default", hl_keyword, span, "default_case");
            try b.space(1);
            try emitAstExprWithLabel(b, default_case.label, default_case.header_span);
            try b.simple(":", hl_operator, default_case.header_span, "default_case");
            try b.newline(1);
            try emitAstStmt(b, default_case.stmt, indentation + 1);
        },
        .@"if" => |if_stmt| {
            try b.indent(indentation);
            try b.simple("if", hl_keyword, span, "if");
            try b.space(1);
            try b.simple("(", hl_operator, span, "if");
            try emitAstExpr(b, if_stmt.cond);
            try b.simple(")", hl_operator, span, "if");
            try b.newline(1);
            try emitAstStmt(b, if_stmt.if_true, indentation);
            if (if_stmt.if_false) |if_false| {
                try b.indent(indentation);
                try b.simple("else", hl_keyword, span, "if");
                try b.newline(1);
                try emitAstStmt(b, if_false, indentation);
            }
        },
    }
}

pub fn formatAst(program: *const lib.ast.Program, state: *const lib.State, arena: std.mem.Allocator, include_types: bool) ![]const Element {
    var builder = Builder.init(arena, state);
    builder.include_types = include_types;
    for (program.declarations.items) |declaration| {
        try emitAstDeclaration(&builder, declaration, 0);
    }
    return builder.finish();
}

fn emitTackyValue(b: *Builder, value: lib.tacky.Value, span: lib.Span) !void {
    switch (value) {
        .variable => |identifier| {
            const extras = [_]TokenData{.{ .key = "name", .value = identifier.str }};
            try b.tokenWithSpan(identifier.str, hl_ident, span, "variable", &extras);
        },
        .constant => |constant| {
            const text = try formatConstant(constant, b.arena);
            try b.literal(constant, text, span, "constant", null);
        },
    }
}

fn emitTackyInstruction(b: *Builder, instruction: lib.tacky.Instruction, indentation: usize) !void {
    const span = instruction.span;
    try b.indent(indentation);
    switch (instruction.tag) {
        .ret => |value| {
            try b.simple("ret", hl_instruction, span, "ret");
            try b.space(1);
            try emitTackyValue(b, value, span);
        },
        .unary => |unary| {
            try emitTackyValue(b, unary.dst, span);
            try b.space(1);
            try b.simple("=", hl_operator, span, "unary");
            try b.space(1);
            try b.simple(@tagName(unary.op), hl_instruction, span, "unary");
            try b.space(1);
            try emitTackyValue(b, unary.src, span);
        },
        .binary => |binary| {
            try emitTackyValue(b, binary.dst, span);
            try b.space(1);
            try b.simple("=", hl_operator, span, "binary");
            try b.space(1);
            try b.simple(@tagName(binary.op), hl_instruction, span, "binary");
            try b.space(1);
            try emitTackyValue(b, binary.lhs, span);
            try b.simple(",", hl_operator, span, "binary");
            try b.space(1);
            try emitTackyValue(b, binary.rhs, span);
        },
        .copy => |src_dst| {
            try emitTackyValue(b, src_dst.dst, span);
            try b.space(1);
            try b.simple("=", hl_operator, span, "copy");
            try b.space(1);
            try emitTackyValue(b, src_dst.src, span);
        },
        .jmp => |target| {
            try b.simple("jmp", hl_instruction, span, "jmp");
            try b.space(1);
            try b.simple(target.str, hl_ident, span, "label");
        },
        .jz => |jump| {
            try b.simple("jz", hl_instruction, span, "jz");
            try b.space(1);
            try emitTackyValue(b, jump.cond, span);
            try b.space(1);
            try b.simple("->", hl_operator, span, "jz");
            try b.space(1);
            try b.simple(jump.target.str, hl_ident, span, "label");
        },
        .jnz => |jump| {
            try b.simple("jnz", hl_instruction, span, "jnz");
            try b.space(1);
            try emitTackyValue(b, jump.cond, span);
            try b.space(1);
            try b.simple("->", hl_operator, span, "jnz");
            try b.space(1);
            try b.simple(jump.target.str, hl_ident, span, "label");
        },
        .label => |label| {
            try b.simple(label.str, hl_ident, span, "label");
            try b.simple(":", hl_operator, span, "label");
        },
        .comment => |comment| {
            try b.simple(";;", hl_comment, span, "comment");
            try b.space(1);
            try b.simple(comment, hl_comment, span, "comment");
        },
        .call => |call| {
            try emitTackyValue(b, call.dst, span);
            try b.space(1);
            try b.simple("=", hl_operator, span, "call");
            try b.space(1);
            try b.simple("call", hl_instruction, span, "call");
            try b.space(1);
            try b.simple(call.name.str, hl_ident, span, "function");
            try b.simple("(", hl_operator, span, "call");
            for (call.args, 0..) |arg, i| {
                if (i != 0) {
                    try b.simple(",", hl_operator, span, "call");
                    try b.space(1);
                }
                try emitTackyValue(b, arg, span);
            }
            try b.simple(")", hl_operator, span, "call");
        },
        .sign_extend => |src_dst| try emitTackySrcDst(b, "sign_extend", src_dst, span),
        .truncate => |src_dst| try emitTackySrcDst(b, "truncate", src_dst, span),
        .zero_extend => |src_dst| try emitTackySrcDst(b, "zero_extend", src_dst, span),
        .convert => |src_dst| try emitTackySrcDst(b, "convert", src_dst, span),
        .get_addr => |src_dst| try emitTackySrcDst(b, "get_addr", src_dst, span),
        .load => |src_dst| try emitTackySrcDst(b, "load", src_dst, span),
        .store => |src_dst| try emitTackySrcDst(b, "store", src_dst, span),
    }
    try b.newline(1);
}

fn emitTackySrcDst(b: *Builder, name: []const u8, src_dst: lib.tacky.Instruction.SrcDst, span: lib.Span) !void {
    try emitTackyValue(b, src_dst.dst, span);
    try b.space(1);
    try b.simple("=", hl_operator, span, name);
    try b.space(1);
    try b.simple(name, hl_instruction, span, name);
    try b.space(1);
    try emitTackyValue(b, src_dst.src, span);
}

pub fn formatTacky(program: *const lib.tacky.Program, state: *const lib.State, arena: std.mem.Allocator) ![]const Element {
    var b = Builder.init(arena, state);
    for (program.declarations.items) |declaration| {
        switch (declaration) {
            .function => |function| {
                try b.simple("function", hl_keyword, null, "function");
                try b.space(1);
                try b.simple(function.name.str, hl_ident, null, "function");
                try b.simple("(", hl_operator, null, "function");
                for (function.params, 0..) |param, i| {
                    if (i != 0) {
                        try b.simple(",", hl_operator, null, "function");
                        try b.space(1);
                    }
                    try emitAstType(&b, param.ty, param.span);
                    try b.space(1);
                    try b.simple(param.name.str, hl_ident, param.span, "parameter");
                }
                try b.simple(")", hl_operator, null, "function");
                try b.simple(":", hl_operator, null, "function");
                try b.newline(1);
                for (function.body.items) |instruction| {
                    try emitTackyInstruction(&b, instruction, 1);
                }
                try b.newline(1);
            },
            .variable => |variable| {
                try b.simple("variable", hl_keyword, null, "variable");
                try b.space(1);
                try b.simple(variable.name.str, hl_ident, null, "variable");
                try b.space(1);
                try b.simple(":", hl_operator, null, "variable");
                try b.space(1);
                try emitAstType(&b, variable.ty, null);
                try b.space(1);
                try b.simple("=", hl_operator, null, "variable");
                try b.space(1);
                const init_name = @tagName(std.meta.activeTag(variable.init));
                try b.simple(init_name, hl_keyword, null, "initializer");
                try b.newline(2);
            },
        }
    }
    return b.finish();
}

fn registerName(arena: std.mem.Allocator, register: lib.assembly.Register) ![]const u8 {
    return switch (register) {
        .stack_pointer => "%rsp",
        .base_pointer => "%rbp",
        else => blk: {
            if (register.xmmNumber()) |number| {
                break :blk try std.fmt.allocPrint(arena, "%xmm{}", .{number});
            }
            break :blk try std.fmt.allocPrint(arena, "%{s}", .{@tagName(register)});
        },
    };
}

fn asmTypeSuffix(ty: lib.assembly.Type) []const u8 {
    return switch (ty) {
        .longword => "l",
        .quadword => "q",
        .single => "ss",
        .double => "sd",
    };
}

fn emitAsmOperand(b: *Builder, operand: lib.assembly.Operand, span: lib.Span) !void {
    switch (operand) {
        .imm => |value| {
            const constant: lib.Constant = .{ .long = value };
            var extras = std.ArrayList(TokenData).empty;
            try literalData(b.arena, constant, &extras, null);
            const text = try std.fmt.allocPrint(b.arena, "${d}", .{value});
            try b.tokenWithSpan(text, hl_literal, span, "immediate", extras.items);
        },
        .reg => |register| {
            const text = try registerName(b.arena, register);
            try b.simple(text, hl_type, span, "register");
        },
        .pseudo => |identifier| {
            const extras = [_]TokenData{.{ .key = "name", .value = identifier.str }};
            try b.tokenWithSpan(identifier.str, hl_ident, span, "pseudoregister", &extras);
        },
        .data => |identifier| {
            const text = try std.fmt.allocPrint(b.arena, "{s}(%rip)", .{identifier.str});
            try b.simple(text, hl_ident, span, "data");
        },
        .constant => |identifier| {
            const text = try std.fmt.allocPrint(b.arena, ".L{s}(%rip)", .{identifier.str});
            try b.simple(text, hl_ident, span, "constant");
        },
        .memory => |memory| {
            if (memory.offset != 0) {
                const constant: lib.Constant = .{ .long = memory.offset };
                var extras = std.ArrayList(TokenData).empty;
                try literalData(b.arena, constant, &extras, null);
                const text = try std.fmt.allocPrint(b.arena, "{d}", .{memory.offset});
                try b.tokenWithSpan(text, hl_literal, span, "memory_offset", extras.items);
            }
            try b.simple("(", hl_operator, span, "memory");
            try b.simple(try registerName(b.arena, memory.reg), hl_type, span, "register");
            try b.simple(")", hl_operator, span, "memory");
        },
    }
}

fn emitAsmInstruction(b: *Builder, instruction: lib.assembly.Instruction, indentation: usize) !void {
    const span = instruction.span;
    try b.indent(indentation);

    switch (instruction.tag) {
        .lea => |lea| {
            try b.simple("leaq", hl_instruction, span, "lea");
            try b.space(1);
            try emitAsmOperand(b, lea.src, span);
            try b.simple(",", hl_operator, span, "lea");
            try b.space(1);
            try emitAsmOperand(b, lea.dst, span);
        },
        .mov => |mov| {
            const name = try std.fmt.allocPrint(b.arena, "mov{s}", .{asmTypeSuffix(mov.ty)});
            try b.simple(name, hl_instruction, span, "mov");
            try b.space(1);
            try emitAsmOperand(b, mov.src, span);
            try b.simple(",", hl_operator, span, "mov");
            try b.space(1);
            try emitAsmOperand(b, mov.dst, span);
        },
        .movsx => |movsx| {
            try b.simple("movslq", hl_instruction, span, "movsx");
            try b.space(1);
            try emitAsmOperand(b, movsx.src, span);
            try b.simple(",", hl_operator, span, "movsx");
            try b.space(1);
            try emitAsmOperand(b, movsx.dst, span);
        },
        .movzx => |movzx| {
            try b.simple("movzbl", hl_instruction, span, "movzx");
            try b.space(1);
            try emitAsmOperand(b, movzx.src, span);
            try b.simple(",", hl_operator, span, "movzx");
            try b.space(1);
            try emitAsmOperand(b, movzx.dst, span);
        },
        .unary => |unary| {
            const op_name = switch (unary.operator) {
                .bit_not => "not",
                .negate => "neg",
                .not => "not",
            };
            const name = try std.fmt.allocPrint(b.arena, "{s}{s}", .{ op_name, asmTypeSuffix(unary.ty) });
            try b.simple(name, hl_instruction, span, "unary");
            try b.space(1);
            try emitAsmOperand(b, unary.operand, span);
        },
        .binary => |binary| {
            const op_name = binary.operator.intOpStr() orelse binary.operator.floatOpStr() orelse @tagName(binary.operator);
            const name = try std.fmt.allocPrint(b.arena, "{s}{s}", .{ op_name, asmTypeSuffix(binary.ty) });
            try b.simple(name, hl_instruction, span, "binary");
            try b.space(1);
            try emitAsmOperand(b, binary.src, span);
            try b.simple(",", hl_operator, span, "binary");
            try b.space(1);
            try emitAsmOperand(b, binary.dst, span);
        },
        .zero_out => |zero_out| {
            const name = try std.fmt.allocPrint(b.arena, "zero_out{s}", .{asmTypeSuffix(zero_out.ty)});
            try b.simple(name, hl_instruction, span, "zero_out");
            try b.space(1);
            try emitAsmOperand(b, zero_out.operand, span);
        },
        .cmp => |cmp| {
            const name = try std.fmt.allocPrint(b.arena, "cmp{s}", .{asmTypeSuffix(cmp.ty)});
            try b.simple(name, hl_instruction, span, "cmp");
            try b.space(1);
            try emitAsmOperand(b, cmp.lhs, span);
            try b.simple(",", hl_operator, span, "cmp");
            try b.space(1);
            try emitAsmOperand(b, cmp.rhs, span);
        },
        .idiv => |idiv| {
            const name = try std.fmt.allocPrint(b.arena, "idiv{s}", .{asmTypeSuffix(idiv.ty)});
            try b.simple(name, hl_instruction, span, "idiv");
            try b.space(1);
            try emitAsmOperand(b, idiv.operand, span);
        },
        .div => |div| {
            const name = try std.fmt.allocPrint(b.arena, "div{s}", .{asmTypeSuffix(div.ty)});
            try b.simple(name, hl_instruction, span, "div");
            try b.space(1);
            try emitAsmOperand(b, div.operand, span);
        },
        .cdq => |ty| {
            try b.simple(if (ty == .quadword) "cqo" else "cdq", hl_instruction, span, "cdq");
        },
        .label => |label| {
            try b.simple(label.str, hl_ident, span, "label");
            try b.simple(":", hl_operator, span, "label");
        },
        .jump => |target| {
            try b.simple("jmp", hl_instruction, span, "jump");
            try b.space(1);
            try b.simple(target.str, hl_ident, span, "label");
        },
        .jump_cc => |jump| {
            const name = try std.fmt.allocPrint(b.arena, "j{s}", .{jump.cc.format()});
            try b.simple(name, hl_instruction, span, "jump_cc");
            try b.space(1);
            try b.simple(jump.target.str, hl_ident, span, "label");
        },
        .set_cc => |set| {
            const name = try std.fmt.allocPrint(b.arena, "set{s}", .{set.cc.format()});
            try b.simple(name, hl_instruction, span, "set_cc");
            try b.space(1);
            try emitAsmOperand(b, set.operand, span);
        },
        .push => |operand| {
            try b.simple("pushq", hl_instruction, span, "push");
            try b.space(1);
            try emitAsmOperand(b, operand, span);
        },
        .call => |identifier| {
            try b.simple("call", hl_instruction, span, "call");
            try b.space(1);
            try b.simple(identifier.str, hl_ident, span, "function");
        },
        .comment => |comment| {
            try b.simple("#", hl_comment, span, "comment");
            try b.space(1);
            try b.simple(comment, hl_comment, span, "comment");
        },
        .convert => |convert| {
            try b.simple("convert", hl_instruction, span, "convert");
            try b.space(1);
            try b.simple(@tagName(convert.src_ty), hl_type, span, "type");
            try b.simple("->", hl_operator, span, "convert");
            try b.simple(@tagName(convert.dst_ty), hl_type, span, "type");
            try b.space(1);
            try emitAsmOperand(b, convert.src, span);
            try b.simple(",", hl_operator, span, "convert");
            try b.space(1);
            try emitAsmOperand(b, convert.dst, span);
        },
        .ret => try b.simple("ret", hl_instruction, span, "ret"),
    }
    try b.newline(1);
}

pub fn formatAssembly(program: *const lib.assembly.Program, state: *const lib.State, arena: std.mem.Allocator) ![]const Element {
    var b = Builder.init(arena, state);

    for (program.variables.items) |variable| {
        try b.simple("variable", hl_keyword, null, "variable");
        try b.space(1);
        try b.simple(variable.name.str, hl_ident, null, "variable");
        try b.space(1);
        try b.simple("global", hl_keyword, null, "variable");
        try b.simple("=", hl_operator, null, "variable");
        try b.simple(if (variable.global) "true" else "false", hl_literal, null, "variable");
        try b.space(1);
        try b.simple("align", hl_keyword, null, "variable");
        try b.simple("=", hl_operator, null, "variable");
        const align_text = try std.fmt.allocPrint(arena, "{d}", .{variable.alignment});
        try b.simple(align_text, hl_literal, null, "variable");
        try b.newline(2);
    }

    var constant_iter = program.constants.valueIterator();
    while (constant_iter.next()) |constant| {
        try b.simple("constant", hl_keyword, null, "constant");
        try b.space(1);
        try b.simple(constant.name.str, hl_ident, null, "constant");
        try b.space(1);
        try b.simple("align", hl_keyword, null, "constant");
        try b.simple("=", hl_operator, null, "constant");
        const align_text = try std.fmt.allocPrint(arena, "{d}", .{constant.alignment});
        try b.simple(align_text, hl_literal, null, "constant");
        try b.newline(2);
    }

    for (program.functions.items) |function| {
        try b.simple("function", hl_keyword, null, "function");
        try b.space(1);
        try b.simple(function.name.str, hl_ident, null, "function");
        try b.simple("(", hl_operator, null, "function");
        try b.simple("global", hl_keyword, null, "function");
        try b.simple("=", hl_operator, null, "function");
        try b.simple(if (function.global) "true" else "false", hl_literal, null, "function");
        try b.simple(")", hl_operator, null, "function");
        try b.simple(":", hl_operator, null, "function");
        try b.newline(1);
        for (function.instructions.items) |instruction| {
            try emitAsmInstruction(&b, instruction, 1);
        }
        try b.newline(1);
    }

    return b.finish();
}
