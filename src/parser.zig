const lib = @import("root.zig");
const std = @import("std");

const Token = lib.Token;
const Identifier = lib.Identifier;
const ast = lib.ast;
const Expr = ast.Expr;
const Stmt = ast.Stmt;
const Span = lib.Span;
const TokenConsumer = lib.utils.TokenConsumer;
const sliceContains = lib.utils.sliceContains;

pub const Error = error{ Invalid, OutOfMemory };
const MAX_SPECIFIERS_IN_TYPE = 3;

pub fn parse(tokens: []const Token, state: *lib.State) Error!ast.Program {
    var parser = Parser.new(tokens, state);
    return parser.run();
}

const Parser = struct {
    tokens: TokenConsumer,
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    identifiers: *Identifier.Interner,
    compiler_state: *lib.State,

    const Self = @This();

    fn new(tokens: []const Token, state: *lib.State) Self {
        return Self{
            .tokens = TokenConsumer.new(tokens, &state.diagnostics, state.arena, .parse),
            .arena = state.arena,
            .gpa = state.gpa,
            .identifiers = &state.identifiers,
            .compiler_state = state,
        };
    }

    fn run(self: *Self) Error!ast.Program {
        var declarations = std.ArrayList(ast.Declaration).empty;
        while (self.tokens.peek() != null) {
            const decl = try self.parseDeclaration();
            try declarations.append(self.arena, decl);
        }

        return ast.Program{
            .declarations = declarations,
            .builtin_instantiations = lib.Builtin.Store.init(self.gpa),
        };
    }

    fn parseStmt(self: *Self) Error!*Stmt {
        const start = (try self.tokens.peekOrError()).span;
        if (self.tokens.next()) |token| {
            switch (token.tag) {
                .open_brace => {
                    self.tokens.goBack();
                    const block = try self.parseBlock();
                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{ .compound = block }, span);
                },
                .ident => {
                    if (self.tokens.peek()) |peeked| {
                        if (peeked.tag == .colon) {
                            self.tokens.goBack();
                            const name = try self.tokens.consumeIdent();
                            self.tokens.advance();
                            const body = try self.parseStmt();
                            const span = start.join(body.span);

                            return self.newStmt(.{ .label = .{ .name = name, .stmt = body } }, span);
                        }
                    }

                    self.tokens.goBack();
                    const expr = try self.parseExpr(0);
                    try self.tokens.consume(.semicolon);
                    return self.newStmt(.{ .expr = expr }, expr.span);
                },
                .goto => {
                    const name = try self.tokens.consumeIdent();
                    try self.tokens.consume(.semicolon);
                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{ .goto = name }, span);
                },
                .@"if" => {
                    try self.tokens.consume(.open_paren);
                    const cond = try self.parseExpr(0);
                    try self.tokens.consume(.close_paren);
                    const if_true = try self.parseStmt();

                    const if_false = if (self.tokens.consumeIfPresent(.@"else"))
                        try self.parseStmt()
                    else
                        null;

                    const end = self.tokens.prev().span;
                    const span = start.join(end);
                    return self.newStmt(.{ .@"if" = .{ .cond = cond, .if_true = if_true, .if_false = if_false } }, span);
                },
                .@"return" => {
                    if ((try self.tokens.peekOrError()).tag == .semicolon) {
                        try self.tokens.addDiagnostic("return without a value is not supported", token.span);
                        return Error.Invalid;
                    }
                    const return_val = try self.parseExpr(0);
                    try self.tokens.consume(.semicolon);
                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{ .@"return" = return_val }, span);
                },
                .semicolon => {
                    return self.newStmt(.{ .null = {} }, token.span);
                },
                .@"break" => {
                    try self.tokens.consume(.semicolon);
                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{ .@"break" = null }, span);
                },
                .@"continue" => {
                    try self.tokens.consume(.semicolon);
                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{ .@"continue" = null }, span);
                },
                .@"while" => {
                    try self.tokens.consume(.open_paren);
                    const cond = try self.parseExpr(0);
                    try self.tokens.consume(.close_paren);
                    const body = try self.parseStmt();
                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{
                        .@"while" = .{
                            .cond = cond,
                            .body = body,
                            .label = try self.identifiers.random("while"),
                        },
                    }, span);
                },
                .do => {
                    const body = try self.parseStmt();
                    try self.tokens.consume(.@"while");
                    try self.tokens.consume(.open_paren);
                    const cond = try self.parseExpr(0);
                    try self.tokens.consume(.close_paren);
                    try self.tokens.consume(.semicolon);

                    const span = start.join(self.tokens.prev().span);
                    return self.newStmt(.{
                        .do_while = .{
                            .cond = cond,
                            .body = body,
                            .label = try self.identifiers.random("do_while"),
                        },
                    }, span);
                },
                .@"for" => {
                    try self.tokens.consume(.open_paren);
                    const init = try self.parseForInit();
                    const condition = try self.parseExprOrNothing();
                    try self.tokens.consume(.semicolon);
                    const post = try self.parseExprOrNothing();
                    try self.tokens.consume(.close_paren);

                    const body = try self.parseStmt();
                    const span = start.join(self.tokens.prev().span);

                    return self.newStmt(.{
                        .@"for" = .{
                            .init = init,
                            .cond = condition,
                            .post = post,
                            .body = body,
                            .label = try self.identifiers.random("for"),
                        },
                    }, span);
                },
                .@"switch" => {
                    try self.tokens.consume(.open_paren);
                    const value = try self.parseExpr(0);
                    try self.tokens.consume(.close_paren);
                    const body = try self.parseStmt();
                    const span = start.join(self.tokens.prev().span);

                    return self.newStmt(.{
                        .@"switch" = .{
                            .value = value,
                            .body = body,
                            .label = try self.identifiers.random("switch"),

                            .case_set = ast.Switch.CaseSet.init(self.arena),
                            .cases = std.ArrayList(ast.SwitchCase).empty,
                            .default_case = null,
                        },
                    }, span);
                },
                .case => {
                    const constant = try self.tokens.consumeLiteral();
                    try self.tokens.consume(.colon);
                    const header_end = self.tokens.prev().span;
                    const stmt = try self.parseStmt();
                    const span = start.join(stmt.span);

                    return self.newStmt(.{
                        .case = .{
                            .value = constant,
                            .stmt = stmt,
                            .header_span = start.join(header_end),
                            .label = try self.identifiers.random("case"),
                        },
                    }, span);
                },
                .default => {
                    try self.tokens.consume(.colon);
                    const header_end = self.tokens.prev().span;
                    const stmt = try self.parseStmt();
                    const span = start.join(stmt.span);

                    return self.newStmt(.{
                        .default_case = .{
                            .stmt = stmt,
                            .header_span = start.join(header_end),
                            .label = try self.identifiers.random("default_case"),
                        },
                    }, span);
                },
                else => {
                    self.tokens.goBack();
                    const expr = try self.parseExpr(0);
                    try self.tokens.consume(.semicolon);
                    return self.newStmt(.{ .expr = expr }, expr.span);
                },
            }
        } else {
            try self.tokens.addDiagnostic("unexpected end of file, expected statement", self.tokens.currentSpan());
            return Error.Invalid;
        }
    }

    fn parseBlock(self: *Self) Error!ast.Block {
        try self.tokens.consume(.open_brace);
        const statements = try self.parseBlockItems();
        try self.tokens.consume(.close_brace);

        return statements;
    }

    fn parseBlockItems(self: *Self) Error![]ast.BlockItem {
        var items = std.ArrayList(ast.BlockItem).empty;
        defer items.deinit(self.gpa);

        while (self.tokens.peek()) |peeked| {
            if (peeked.tag == .close_brace) {
                break;
            }

            try items.append(self.gpa, try self.parseBlockItem());
        }

        return self.copyToArena(ast.BlockItem, items);
    }

    fn parseBlockItem(self: *Self) Error!ast.BlockItem {
        const peeked = try self.tokens.peekOrError();
        if (isSpecifier(peeked.tag)) {
            const decl = try self.parseDeclaration();
            return ast.BlockItem{ .decl = decl };
        } else {
            const stmt = try self.parseStmt();
            return ast.BlockItem{ .stmt = stmt };
        }
    }

    fn parseDeclaration(self: *Self) Error!ast.Declaration {
        const start = (try self.tokens.peekOrError()).span;
        const meta = try self.consumeTypeAndStorageClass();
        var declarator = try self.parseDeclarator();
        var type_info = try declarator.process(meta.ty, self.tokens.diagnostics, self.arena);
        const end = self.tokens.prev().span;
        const span = start.join(end);

        if (type_info.ty == .function) {
            const params = type_info.params.?;

            const peeked = try self.tokens.peekOrError();
            const body: ?ast.Block = switch (peeked.tag) {
                .semicolon => blk: {
                    self.tokens.advance();
                    type_info.ty.function.defined = false;
                    break :blk null;
                },
                .open_brace => blk: {
                    type_info.ty.function.defined = true;
                    const body = try self.parseBlock();
                    break :blk body;
                },
                else => {
                    try self.tokens.diagnostics.failWith(.parse, "unexpected character. expected ';' or '{'", peeked.span);
                    unreachable;
                },
            };

            const return_type = type_info.ty.function.return_type;

            return ast.Declaration{ .function = .{
                .name = type_info.ident,
                .name_span = type_info.name_span,
                .span = span,
                .body = body,
                .params = params,
                .return_type = return_type,
                .storage_class = meta.storage_class,
            } };
        } else {
            const next = try self.tokens.nextOrError();
            const init: ?*Expr = switch (next.tag) {
                .semicolon => null,
                .equal => blk: {
                    const expr = try self.parseExpr(0);
                    try self.tokens.consume(.semicolon);
                    break :blk expr;
                },
                else => {
                    try self.tokens.diagnostics.failWith(.parse, "unexpected character. expected '=' or ';'", next.span);
                    unreachable;
                },
            };

            return ast.Declaration{ .variable = .{
                .init = init,
                .name = type_info.ident,
                .span = span,
                .ty = type_info.ty,
                .storage_class = meta.storage_class,
            } };
        }
    }

    fn parseExpr(self: *Self, min_precidence: usize) Error!*Expr {
        var lhs = try self.parseAtom();

        while (self.tokens.peek()) |peeked| {
            if (peeked.tag == .question_mark and CONDITIONAL_PRECEDENCE > min_precidence) {
                self.tokens.advance();
                const mhs = try self.parseExpr(0);
                try self.tokens.consume(.colon);
                const rhs = try self.parseExpr(CONDITIONAL_PRECEDENCE);
                const span = lhs.span.join(rhs.span);
                lhs = try self.newExpr(.{ .conditional = .{ .cond = lhs, .if_true = mhs, .if_false = rhs } }, span);
            } else if (tokenToBinaryOperator(peeked)) |op| {
                if (binopPrecedence(op) < min_precidence) {
                    break;
                }

                _ = try self.tokens.nextOrError();

                if (op.isCompoundAssign()) {
                    const rhs = try self.parseExpr(binopPrecedence(op));
                    lhs = try self.compoundAssign(op, lhs, rhs);
                } else if (op == .assign) {
                    const rhs = try self.parseExpr(binopPrecedence(op));
                    const span = lhs.span.join(rhs.span);
                    lhs = try self.newExpr(.{ .assignment = .{ .target = lhs, .value = rhs } }, span);
                } else {
                    const rhs = try self.parseExpr(binopPrecedence(op) + 1);
                    const span = lhs.span.join(rhs.span);
                    lhs = try self.newExpr(.{ .binary = .{ .op = op.lower(), .lhs = lhs, .rhs = rhs } }, span);
                }
            } else {
                break;
            }
        }

        return lhs;
    }

    fn parseAtom(self: *Self) Error!*Expr {
        const next_token = try self.tokens.nextOrError();
        switch (next_token.tag) {
            .ident => |i| {
                if (self.tokens.peek()) |peeked_token| {
                    if (peeked_token.tag == .open_paren) {
                        _ = try self.tokens.nextOrError();
                        const args = try self.parseArguementList();
                        try self.tokens.consume(.close_paren);
                        const span = next_token.span.join(self.tokens.prev().span);

                        const name_str = i.str;
                        const expr = if (lib.Builtin.fromStr(name_str)) |builtin|
                            try self.newExpr(.{ .builtin = .{ .builtin = builtin, .args = args } }, span)
                        else
                            try self.newExpr(.{ .call = .{ .args = args, .name = i } }, span);

                        return self.postfix(expr);
                    }
                }

                const expr = try self.newExpr(.{ .variable = i }, next_token.span);
                return self.postfix(expr);
            },
            .open_paren => {
                const open = next_token.span;

                const expr = if (self.isTypeNext()) blk: {
                    const base_ty = try self.consumeType();
                    var abstract_declarator = try self.parseAbstractDeclarator();
                    const resulting_type = try abstract_declarator.process(base_ty, self.arena);
                    try self.tokens.consume(.close_paren);
                    const inner_expr = try self.parseAtom();
                    const close = self.tokens.prev().span;
                    break :blk try self.newExpr(
                        .{ .cast = .{ .target_type = resulting_type, .expr = inner_expr } },
                        open.join(close),
                    );
                } else blk: {
                    const inner_expr = try self.parseExpr(0);
                    try self.tokens.consume(.close_paren);
                    const close = self.tokens.prev().span;
                    inner_expr.span = open.join(close);
                    break :blk inner_expr;
                };

                return self.postfix(expr);
            },
            .literal => |c| {
                const span = next_token.span;
                const expr = try self.newExpr(.{ .literal = c }, span);
                // it doesnt make sense to have a postfix operator on a constant, but we look for it anyway,
                // so that if this is done, we give a more useful error like "invalid lvalue", instead of "unexpected characters"
                return self.postfix(expr);
            },
            .inf_double => {
                const expr = try self.newExpr(.{ .literal = .{ .double = std.math.inf(f64) } }, next_token.span);
                return self.postfix(expr);
            },
            .inf_float => {
                const expr = try self.newExpr(.{ .literal = .{ .float = std.math.inf(f32) } }, next_token.span);
                return self.postfix(expr);
            },
            .nan_double => {
                const expr = try self.newExpr(.{ .literal = .{ .double = std.math.nan(f64) } }, next_token.span);
                return self.postfix(expr);
            },
            .nan_float => {
                const expr = try self.newExpr(.{ .literal = .{ .float = std.math.nan(f32) } }, next_token.span);
                return self.postfix(expr);
            },
            .hyphen => return self.unary(.negate),
            .bang => return self.unary(.not),
            .tilde => return self.unary(.bitwise_not),
            .ampersand => return self.addrOf(),
            .asterisk => return self.deref(),
            .increment => return self.prefixIncDec(.increment),
            .decrement => return self.prefixIncDec(.decrement),
            else => {
                const span = self.tokens.currentSpan();
                if (self.tokens.peek()) |found| {
                    const message = std.fmt.allocPrint(self.arena, "unexpected token: {s}, expected expression", .{@tagName(found.tag)}) catch "unexpected token";
                    try self.tokens.addDiagnostic(message, span);
                } else {
                    try self.tokens.addDiagnostic("unexpected end of file, expected expression", span);
                }

                return Error.Invalid;
            },
        }

        unreachable;
    }

    fn consumeTypeAndStorageClass(self: *Self) Error!TypeAndStorageClass {
        const start = self.tokens.currentSpan();
        var num_specifiers: usize = 0;
        var specifiers: [MAX_SPECIFIERS_IN_TYPE + 1]Specifier = undefined;

        while (self.tokens.peek()) |peeked| {
            const specifier = tokenToSpecifier(peeked.tag) orelse break;

            if (num_specifiers >= (MAX_SPECIFIERS_IN_TYPE + 1)) {
                try self.tokens.addDiagnostic("too many specifiers for a type. no valid type has this many specifiers", start.join(peeked.span));
                return Error.Invalid;
            }

            specifiers[num_specifiers] = specifier;
            num_specifiers += 1;

            self.tokens.advance();
        }

        const span = start.join(self.tokens.currentSpan());
        return self.parseTypeAndStorageClass(specifiers[0..num_specifiers], span);
    }

    const TypeAndStorageClass = struct {
        ty: lib.types.Type,
        storage_class: lib.types.StorageClass,
    };
    fn parseTypeAndStorageClass(self: *Self, specifiers: []Specifier, span: Span) Error!TypeAndStorageClass {
        var types = std.ArrayList(Specifier).empty;
        var storage_classes = std.ArrayList(Specifier).empty;
        defer types.deinit(self.gpa);
        defer storage_classes.deinit(self.gpa);

        for (specifiers) |specifier| {
            switch (specifier) {
                .int, .long, .unsigned, .signed, .float, .double => {
                    try types.append(self.gpa, specifier);
                },
                .static, .@"extern" => {
                    try storage_classes.append(self.gpa, specifier);
                },
                .void => {
                    try self.tokens.addDiagnostic("void type is not supported", span);
                    return Error.Invalid;
                },
            }
        }

        const ty = try self.parseTypeList(types.items, span);

        if (storage_classes.items.len > 1) {
            try self.tokens.addDiagnostic("multiple storage class specifiers are not allowed", span);
            return Error.Invalid;
        }

        const storage_class = if (storage_classes.items.len == 1)
            switch (storage_classes.items[0]) {
                .static => lib.types.StorageClass.static,
                .@"extern" => lib.types.StorageClass.@"extern",
                else => unreachable,
            }
        else
            lib.types.StorageClass.none;

        return TypeAndStorageClass{
            .ty = ty,
            .storage_class = storage_class,
        };
    }

    fn prefixIncDec(self: *Self, op: ast.IncDec) Error!*Expr {
        const start = self.tokens.currentSpan();
        const expr = try self.parseAtom();
        const span = start.join(expr.span);
        return self.newExpr(.{ .prefix = .{ .op = op, .target = expr } }, span);
    }

    fn unary(self: *Self, operator: ast.UnaryOperator) Error!*Expr {
        const start = self.tokens.currentSpan();
        const expr = try self.parseAtom();
        const span = start.join(expr.span);
        return self.newExpr(.{ .unary = .{ .op = operator, .expr = expr } }, span);
    }

    fn addrOf(self: *Self) Error!*Expr {
        const start = self.tokens.currentSpan();
        const expr = try self.parseAtom();
        const span = start.join(expr.span);
        return self.newExpr(.{ .addr_of = expr }, span);
    }

    fn deref(self: *Self) Error!*Expr {
        const start = self.tokens.currentSpan();
        const expr = try self.parseAtom();
        const span = start.join(expr.span);
        return self.newExpr(.{ .deref = expr }, span);
    }

    fn postfix(self: *Self, expr: *Expr) Error!*Expr {
        var new_expr = expr;

        while (self.tokens.peek()) |tok| {
            const op = switch (tok.tag) {
                .increment => ast.IncDec.increment,
                .decrement => ast.IncDec.decrement,
                else => break,
            };

            self.tokens.advance();

            const span = expr.span.join(tok.span);
            new_expr = try self.newExpr(.{ .postfix = .{ .op = op, .target = new_expr } }, span);
        }

        return new_expr;
    }

    fn parseExprOrNothing(self: *Self) Error!?*Expr {
        if (self.tokens.peek()) |peeked| {
            switch (peeked.tag) {
                .semicolon, .close_paren => return null,
                else => return self.parseExpr(0),
            }
        } else {
            try self.tokens.addDiagnostic("unexpected end of file", self.tokens.currentSpan());
            return Error.Invalid;
        }
    }

    fn parseParamList(self: *Self) Error!?[]ParamInfo {
        if (!self.tokens.consumeIfPresent(.open_paren)) {
            return null;
        }

        if ((try self.tokens.peekOrError()).tag == .void) {
            self.tokens.advance();
            try self.tokens.consume(.close_paren);
            return &.{};
        } else {
            var params = std.ArrayList(ParamInfo).empty;
            defer params.deinit(self.gpa);

            var i: usize = 0;
            while (self.tokens.peek()) |peeked| {
                if (peeked.tag == .close_paren) {
                    break;
                }

                if (i != 0) {
                    try self.tokens.consume(.comma);
                }

                const param = try self.parseParam();
                try params.append(self.gpa, param);

                i += 1;
            }

            if (i == 0) {
                try self.tokens.addDiagnostic("expected at least one parameter, or void", self.tokens.currentSpan());
                return Error.Invalid;
            }

            try self.tokens.consume(.close_paren);
            return try self.copyToArena(ParamInfo, params);
        }
    }

    fn parseArguementList(self: *Self) Error![]*Expr {
        if (self.tokens.peek()) |t| {
            if (t.tag == .close_paren) {
                return &[0]*Expr{};
            }
        }

        var args = std.ArrayList(*Expr).empty;
        defer args.deinit(self.gpa);

        const first_expr = try self.parseExpr(0);
        try args.append(self.gpa, first_expr);

        while (self.tokens.peek()) |tok| {
            if (tok.tag == .close_paren) {
                break;
            }

            try self.tokens.consume(.comma);
            const expr = try self.parseExpr(0);
            try args.append(self.gpa, expr);
        }

        return self.copyToArena(*Expr, args);
    }

    fn parseVariableDeclaration(self: *Self) Error!ast.VariableDeclaration {
        const decl = try self.parseDeclaration();

        switch (decl) {
            .variable => |v| return v,
            .function => |f| {
                try self.tokens.addDiagnostic("expected variable declaration, found function declaration", f.span);
                return Error.Invalid;
            },
        }
    }

    fn parseForInit(self: *Self) Error!ast.ForInit {
        if (self.tokens.peek()) |peeked| {
            if (peeked.tag == .semicolon) {
                self.tokens.advance();
                return .none;
            }

            if (isSpecifier(peeked.tag)) {
                const decl = try self.parseVariableDeclaration();

                if (decl.storage_class != .none) {
                    try self.tokens.addDiagnostic("variable declared in for loop header cannot have storage class", decl.span);
                    return Error.Invalid;
                }

                return .{ .decl = decl };
            } else {
                const expr = try self.parseExpr(0);
                try self.tokens.consume(.semicolon);
                return .{ .expr = expr };
            }
        } else {
            try self.tokens.addDiagnostic("unexpected end of file, expected for loop initializer", self.tokens.currentSpan());
            return Error.Invalid;
        }
    }

    fn newExpr(self: *Self, tag: Expr.Tag, span: Span) Error!*Expr {
        const expr = try self.arena.create(Expr);
        expr.* = Expr{
            .tag = tag,
            .span = span,
            // SAFETY: placeholder, never read
            .ty = undefined,
        };
        return expr;
    }

    fn newStmt(self: *Self, tag: Stmt.Tag, span: Span) Error!*Stmt {
        const stmt = try self.arena.create(Stmt);
        stmt.* = Stmt{
            .tag = tag,
            .span = span,
        };
        return stmt;
    }

    fn compoundAssign(self: *Self, op: BinaryOperator, target: *Expr, value: *Expr) Error!*Expr {
        const lowered_op: ast.BinaryOperator = switch (op) {
            .add_assign => .add,
            .sub_assign => .sub,
            .mul_assign => .mul,
            .div_assign => .div,
            .rem_assign => .mod,
            .bit_and_assign => .bit_and,
            .bit_xor_assign => .bit_xor,
            .bit_or_assign => .bit_or,
            .shl_assign => .shl,
            .shr_assign => .shr,
            else => std.debug.panic("invalid compound assign operator: {}", .{op}),
        };

        const span = target.span.join(value.span);
        const lhs = try self.cloneExpr(target);
        const binary_expr = try self.newExpr(.{ .binary = .{ .op = lowered_op, .lhs = lhs, .rhs = value } }, span);
        return self.newExpr(.{ .assignment = .{ .target = target, .value = binary_expr } }, span);
    }

    fn cloneExpr(self: *Self, expr: *const Expr) Error!*Expr {
        const tag: Expr.Tag = switch (expr.tag) {
            .variable => |v| .{ .variable = v },
            .literal => |c| .{ .literal = c },
            .cast => |c| .{ .cast = .{
                .target_type = c.target_type,
                .expr = try self.cloneExpr(c.expr),
            } },
            .deref => |e| .{ .deref = try self.cloneExpr(e) },
            .addr_of => |e| .{ .addr_of = try self.cloneExpr(e) },
            .unary => |u| .{ .unary = .{ .op = u.op, .expr = try self.cloneExpr(u.expr) } },
            .binary => |b| .{ .binary = .{
                .op = b.op,
                .lhs = try self.cloneExpr(b.lhs),
                .rhs = try self.cloneExpr(b.rhs),
            } },
            .assignment => |a| .{ .assignment = .{
                .target = try self.cloneExpr(a.target),
                .value = try self.cloneExpr(a.value),
            } },
            .prefix => |p| .{ .prefix = .{ .op = p.op, .target = try self.cloneExpr(p.target) } },
            .postfix => |p| .{ .postfix = .{ .op = p.op, .target = try self.cloneExpr(p.target) } },
            .conditional => |c| .{ .conditional = .{
                .cond = try self.cloneExpr(c.cond),
                .if_true = try self.cloneExpr(c.if_true),
                .if_false = try self.cloneExpr(c.if_false),
            } },
            .call => |c| .{ .call = .{
                .name = c.name,
                .args = try self.cloneExprSlice(c.args),
            } },
            .builtin => |b| .{ .builtin = .{
                .builtin = b.builtin,
                .args = try self.cloneExprSlice(b.args),
            } },
        };

        const clone = try self.newExpr(tag, expr.span);
        clone.ty = expr.ty;
        return clone;
    }

    fn cloneExprSlice(self: *Self, exprs: []const *Expr) Error![]*Expr {
        const cloned = try self.arena.alloc(*Expr, exprs.len);
        for (exprs, 0..) |expr, i| {
            cloned[i] = try self.cloneExpr(expr);
        }
        return cloned;
    }

    fn consumeType(self: *Self) Error!lib.types.Type {
        const start = self.tokens.currentSpan();
        var num_specifiers: usize = 0;
        var specifiers: [MAX_SPECIFIERS_IN_TYPE]Specifier = undefined;

        while (self.tokens.peek()) |peeked| {
            const specifier = tokenToSpecifier(peeked.tag) orelse break;

            if (specifier == .static or specifier == .@"extern") {
                try self.tokens.addDiagnostic("storage class specifiers are not supported here", start.join(peeked.span));
                return Error.Invalid;
            }

            if (num_specifiers >= MAX_SPECIFIERS_IN_TYPE) {
                try self.tokens.addDiagnostic("too many specifiers for a type. no valid type has this many specifiers", start.join(self.tokens.currentSpan()));
                return Error.Invalid;
            }

            specifiers[num_specifiers] = specifier;
            num_specifiers += 1;

            self.tokens.advance();
        }

        const span = start.join(self.tokens.currentSpan());
        return self.parseTypeList(specifiers[0..num_specifiers], span);
    }

    // types list must not include storage classes
    fn parseTypeList(self: *Self, types: []Specifier, span: Span) Error!lib.types.Type {
        if (types.len > MAX_SPECIFIERS_IN_TYPE) {
            try self.tokens.addDiagnostic("too many types for a type. no valid type has this many types", span);
            return Error.Invalid;
        }

        if (types.len == 0) {
            try self.tokens.addDiagnostic("expected type", self.tokens.currentCharSpan());
            return Error.Invalid;
        }

        if (types.len == 1) {
            switch (types[0]) {
                .int, .signed => return .int,
                .unsigned => return .uint,
                .long => return .long,
                .float => return .float,
                .double => return .double,
                .void => {
                    try self.tokens.addDiagnostic("void type is not supported", span);
                    return Error.Invalid;
                },
                .static, .@"extern" => unreachable,
            }
        } else {
            if (lib.utils.bruteForceDuplicateCheck(Specifier, types)) {
                try self.tokens.addDiagnostic("duplicate type specifier", span);
                return Error.Invalid;
            }

            if (types[0] == types[1]) {
                try self.tokens.addDiagnostic("duplicate type specifier", span);
                return Error.Invalid;
            }

            for (types) |s| {
                switch (s) {
                    .float, .double => {
                        try self.tokens.addDiagnostic("float and double cannot be combined with other type types", span);
                        return Error.Invalid;
                    },
                    else => {},
                }
            }

            if (sliceContains(Specifier, types, .unsigned) and
                sliceContains(Specifier, types, .signed))
            {
                try self.tokens.addDiagnostic("signed and unsigned cannot be combined", span);
                return Error.Invalid;
            }

            if (sliceContains(Specifier, types, .unsigned) and
                sliceContains(Specifier, types, .long))
            {
                return .ulong;
            } else if (sliceContains(Specifier, types, .unsigned)) {
                return .uint;
            } else if (sliceContains(Specifier, types, .long)) {
                return .long;
            } else {
                return .int;
            }
        }
    }

    fn parseSimpleDeclarator(self: *Self) Error!Declarator {
        if (self.tokens.next()) |peeked| {
            switch (peeked.tag) {
                .open_paren => {
                    var decl: Declarator = try self.parseDeclarator();
                    try self.tokens.consume(.close_paren);
                    decl.span = decl.span.join(peeked.span).join(self.tokens.currentSpan());
                    return decl;
                },
                .ident => |i| {
                    return .{ .span = peeked.span, .tag = .{ .ident = i } };
                },
                else => {
                    try self.tokens.addDiagnostic("unexpected token. expected identifier or '('", peeked.span);
                    return Error.Invalid;
                },
            }
        } else {
            try self.tokens.addDiagnostic("unexpected end of file, expected declarator", self.tokens.currentSpan());
            return Error.Invalid;
        }
    }

    fn parseDirectDeclarator(self: *Self) Error!Declarator {
        const simple = try self.parseSimpleDeclarator();
        const maybe_params = try self.parseParamList();

        if (maybe_params) |params| {
            const last_span = if (params.len == 0) simple.span else params[params.len - 1].declarator.span;
            const span = simple.span.join(last_span);
            return .{ .span = span, .tag = .{ .func = .{ .params = params, .declarator = try lib.utils.new(self.arena, simple) } } };
        } else {
            return simple;
        }
    }

    fn parseParam(self: *Self) Error!ParamInfo {
        const ty = try self.consumeType();
        const decl = try self.parseDeclarator();
        return .{ .ty = ty, .declarator = decl };
    }

    fn parseDeclarator(self: *Self) Error!Declarator {
        if (self.tokens.peek()) |peeked| {
            if (peeked.tag == .asterisk) {
                self.tokens.advance();
                const inner_decl = try self.parseDeclarator();
                const span = peeked.span.join(inner_decl.span);
                return .{ .span = span, .tag = .{ .pointer = try lib.utils.new(self.arena, inner_decl) } };
            } else {
                return self.parseDirectDeclarator();
            }
        } else {
            try self.tokens.addDiagnostic("unexpected end of file, expected declarator", self.tokens.currentSpan());
            return Error.Invalid;
        }
    }

    /// assumes declarator ends when we hit a ')'
    fn parseAbstractDeclarator(self: *Self) Error!AbstractDeclarator {
        const peeked = try self.tokens.peekOrError();
        return switch (peeked.tag) {
            .close_paren => .base,
            .open_paren => self.parseDirectAbstractDeclarator(),
            .asterisk => {
                self.tokens.advance();
                const inner = try self.parseAbstractDeclarator();
                const ptr = try lib.utils.new(self.arena, inner);
                return .{ .ptr = ptr };
            },
            else => {
                try self.tokens.addDiagnostic("unexpected token in abstract declarator", peeked.span);
                return Error.Invalid;
            },
        };
    }

    fn parseDirectAbstractDeclarator(self: *Self) Error!AbstractDeclarator {
        try self.tokens.consume(.open_paren);
        const decl = try self.parseAbstractDeclarator();
        try self.tokens.consume(.close_paren);
        return decl;
    }

    fn isTypeNext(self: *Self) bool {
        if (self.tokens.peek()) |peeked| {
            return isSpecifier(peeked.tag);
        }
        return false;
    }

    fn copyToArena(self: *const Self, T: type, list: std.ArrayList(T)) Error![]T {
        const slice = try self.arena.alloc(T, list.items.len);
        std.mem.copyForwards(T, slice, list.items);
        return slice;
    }
};

const Specifier = enum { int, long, unsigned, signed, float, double, void, static, @"extern" };

fn isSpecifier(token: Token.Tag) bool {
    return switch (token) {
        .signed => true,
        .unsigned => true,
        .int => true,
        .long => true,
        .float => true,
        .double => true,
        .@"extern" => true,
        .static => true,
        else => false,
    };
}

fn tokenToSpecifier(token: Token.Tag) ?Specifier {
    return switch (token) {
        .signed => Specifier.signed,
        .unsigned => Specifier.unsigned,
        .int => Specifier.int,
        .long => Specifier.long,
        .float => Specifier.float,
        .double => Specifier.double,
        .@"extern" => Specifier.@"extern",
        .static => Specifier.static,
        else => null,
    };
}

const BinaryOperator = enum {
    add,
    sub,
    mul,
    div,
    mod,
    shl,
    shr,
    bit_and,
    bit_xor,
    bit_or,
    @"and",
    @"or",
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    assign,
    add_assign,
    sub_assign,
    mul_assign,
    div_assign,
    rem_assign,
    bit_and_assign,
    bit_xor_assign,
    bit_or_assign,
    shl_assign,
    shr_assign,

    fn lower(self: BinaryOperator) ast.BinaryOperator {
        return switch (self) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
            .div => .div,
            .mod => .mod,
            .shl => .shl,
            .shr => .shr,
            .bit_and => .bit_and,
            .bit_xor => .bit_xor,
            .bit_or => .bit_or,
            .@"and" => .@"and",
            .@"or" => .@"or",
            .eq => .eq,
            .ne => .ne,
            .lt => .lt,
            .le => .le,
            .gt => .gt,
            .ge => .ge,
            .assign => .assign,
            else => @panic("attempted to lower compound assign"),
        };
    }

    fn isCompoundAssign(self: BinaryOperator) bool {
        return switch (self) {
            .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign, .bit_and_assign, .bit_xor_assign, .bit_or_assign, .shl_assign, .shr_assign => true,
            else => false,
        };
    }
};

const CONDITIONAL_PRECEDENCE: usize = 1;
fn binopPrecedence(op: BinaryOperator) usize {
    return switch (op) {
        .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign, .bit_and_assign, .bit_or_assign, .bit_xor_assign, .shl_assign, .shr_assign => 0,
        .@"or" => 2,
        .@"and" => 3,
        .bit_or => 4,
        .bit_xor => 5,
        .bit_and => 6,
        .eq, .ne => 7,
        .gt, .ge, .lt, .le => 8,
        .shl, .shr => 9,
        .add, .sub => 10,
        .mul, .div, .mod => 11,
    };
}

fn tokenToBinaryOperator(token: Token) ?BinaryOperator {
    return switch (token.tag) {
        .equal => .assign,
        .add_equal => .add_assign,
        .sub_equal => .sub_assign,
        .mul_equal => .mul_assign,
        .div_equal => .div_assign,
        .rem_equal => .rem_assign,
        .bit_and_equal => .bit_and_assign,
        .bit_or_equal => .bit_or_assign,
        .bit_xor_equal => .bit_xor_assign,
        .lshift_equal => .shl_assign,
        .rshift_equal => .shr_assign,
        .pipe_pipe => .@"or",
        .ampersand_ampersand => .@"and",
        .pipe => .bit_or,
        .caret => .bit_xor,
        .ampersand => .bit_and,
        .equal_equal => .eq,
        .bang_equal => .ne,
        .greater_than => .gt,
        .greater_equal => .ge,
        .less_than => .lt,
        .less_equal => .le,
        .lshift => .shl,
        .rshift => .shr,
        .add => .add,
        .hyphen => .sub,
        .asterisk => .mul,
        .slash => .div,
        .percent => .mod,

        else => null,
    };
}

// you may look at this, and think i've gone insane. but remember i havent implemented arrays yet.
const AbstractDeclarator = union(enum) {
    ptr: *AbstractDeclarator,
    base,

    fn process(self: *AbstractDeclarator, base_type: lib.Type, arena: std.mem.Allocator) Error!lib.Type {
        switch (self.*) {
            .base => return base_type,
            .ptr => |inner| return inner.process(.{ .pointer = try lib.utils.new(arena, base_type) }, arena),
        }
    }
};

const ParamInfo = struct {
    ty: lib.Type,
    declarator: Declarator,
};

const Declarator = struct {
    span: lib.Span,
    tag: union(enum) {
        ident: Identifier,
        pointer: *Declarator,
        func: struct { params: []ParamInfo, declarator: *Declarator },
    },

    const TypeInfo = struct { ident: Identifier, name_span: lib.Span, ty: lib.Type, params: ?[]lib.ast.FunctionParameter };

    fn process(self: *const Declarator, base_type: lib.Type, diagnostics: *lib.Diagnostics, arena: std.mem.Allocator) Error!TypeInfo {
        switch (self.tag) {
            .ident => |name| return .{ .ident = name, .name_span = self.span, .ty = base_type, .params = null },
            .pointer => |decl| {
                const derived_type = lib.Type{ .pointer = try lib.utils.new(arena, base_type) };
                return decl.process(derived_type, diagnostics, arena);
            },
            .func => |func| {
                switch (func.declarator.tag) {
                    .ident => |name| {
                        var params = try arena.alloc(lib.ast.FunctionParameter, func.params.len);
                        var param_types = try arena.alloc(lib.Type, func.params.len);
                        for (func.params, 0..) |param, i| {
                            const param_type_info = try param.declarator.process(param.ty, diagnostics, arena);

                            if (param_type_info.ty == .function)
                                try diagnostics.failWith(.parse, "function pointers aren't supported in parameters... or anywhere!!!", param.declarator.span);

                            param_types[i] = param_type_info.ty;
                            params[i] = .{
                                .span = param.declarator.span,
                                .name = param_type_info.ident,
                                .ty = param_type_info.ty,
                            };
                        }

                        // haha get it? cuz defined = undefined? no but on a serious note i used it here so that hopefully the program crashes if i dont overwrite it or do something using it later.
                        const function_type = try arena.create(lib.types.FunctionType);
                        function_type.* = .{
                            .parameters = param_types,
                            .return_type = base_type,
                            .defined = undefined,
                        };
                        const derived_type = lib.Type{ .function = function_type };
                        return TypeInfo{
                            .ident = name,
                            .name_span = func.declarator.span,
                            .ty = derived_type,
                            .params = params,
                        };
                    },
                    else => {
                        try diagnostics.failWith(.parse, "can't apply additional type derivations to a function type (aka: this compiler doesn't support function pointers... yet)", func.declarator.span);
                        unreachable;
                    },
                }
            },
        }
    }
};
