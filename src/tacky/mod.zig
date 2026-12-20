const lib = @import("../root.zig");
const std = @import("std");

pub const eval = @import("eval.zig");
pub const transformations = @import("transformations.zig");

pub const Program = struct {
    declarations: std.ArrayList(TopLevel),

    pub fn deinit(self: *Program, allocator: std.mem.Allocator) void {
        for (self.declarations.items) |*declaration| {
            switch (declaration.*) {
                .function => |*function| function.body.deinit(allocator),
                .variable => {},
            }
        }
        self.declarations.deinit(allocator);
    }
};

pub const TopLevel = union(enum) {
    function: Function,
    variable: StaticVariable,

    fn lessThan(context: void, a: TopLevel, b: TopLevel) bool {
        _ = context;
        return switch (a) {
            .variable => |v1| switch (b) {
                .variable => |v2| v1.name.lessThan(v2.name),
                .function => true,
            },
            .function => |f1| switch (b) {
                .variable => false,
                .function => |f2| f1.name.lessThan(f2.name),
            },
        };
    }
};

pub const Function = struct {
    name: lib.Identifier,
    params: []lib.ast.FunctionParameter,
    body: std.ArrayList(Instruction),
    global: bool,
};

pub const StaticVariable = struct {
    name: lib.Identifier,
    global: bool,
    init: lib.symbols.StaticInit,
    ty: lib.Type,
};

pub const BinOp = enum {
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
    eq,
    ne,
    lt,
    le,
    gt,
    ge,

    pub fn fromIncDec(inc_dec: lib.ast.IncDec) BinOp {
        return switch (inc_dec) {
            .increment => .add,
            .decrement => .sub,
        };
    }

    pub fn fromAst(ast: lib.ast.BinaryOperator) BinOp {
        return switch (ast) {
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
            .eq => .eq,
            .ne => .ne,
            .lt => .lt,
            .le => .le,
            .gt => .gt,
            .ge => .ge,
            else => @panic("attempted to lower unsupported operator to IR"),
        };
    }
};

pub const Value = union(enum) {
    constant: lib.Constant,
    variable: lib.Identifier,

    pub fn ty(self: Value, symbols: *const lib.Symbols) lib.Type {
        return switch (self) {
            .constant => |c| c.ty(),
            .variable => |i| symbols.get(i).?.ty,
        };
    }
};

pub const Instruction = struct {
    pub const SrcDst = struct { src: Value, dst: Value };
    pub const Unary = struct { op: lib.ast.UnaryOperator, src: Value, dst: Value };
    pub const Binary = struct { op: BinOp, lhs: Value, rhs: Value, dst: Value };
    pub const Tag = union(enum) {
        ret: Value,
        unary: Unary,
        binary: Binary,
        copy: SrcDst,
        jmp: lib.Identifier,
        jz: struct { cond: Value, target: lib.Identifier },
        jnz: struct { cond: Value, target: lib.Identifier },
        label: lib.Identifier,
        comment: []const u8,
        call: struct { name: lib.Identifier, args: []Value, dst: Value },
        sign_extend: SrcDst,
        truncate: SrcDst,
        zero_extend: SrcDst,
        convert: SrcDst,
        get_addr: SrcDst,
        load: SrcDst,
        store: SrcDst,
    };

    tag: Tag,
    span: lib.Span,
};

///////////////////////////////////////////////////////////////////////////////
//                                  Lowering                                 //
///////////////////////////////////////////////////////////////////////////////

const Instructions = struct {
    list: std.ArrayList(Instruction),
    state: *lib.State,
    span_stack: std.ArrayList(lib.Span),

    fn new(state: *lib.State) Instructions {
        return .{
            .state = state,
            .list = std.ArrayList(Instruction).empty,
            .span_stack = std.ArrayList(lib.Span).empty,
        };
    }

    /// doesnt free instruction list
    fn deinit(self: *Instructions) void {
        self.span_stack.deinit(self.state.gpa);
    }

    fn currentSpan(self: *const Instructions) lib.Span {
        return self.span_stack.last() orelse @panic("called Instructions.currentSpan on empty stack");
    }

    fn pushSpan(self: *Instructions, span: lib.Span) lib.AllocError!void {
        try self.span_stack.append(self.state.gpa, span);
    }

    fn popSpan(self: *Instructions) void {
        _ = self.span_stack.pop();
    }

    fn createTemporary(self: *Instructions, base: []const u8, ty: lib.Type) lib.AllocError!Value {
        const tmp_name = try self.state.identifiers.random(base);
        try self.state.symbols.put(tmp_name, .temporary(ty));
        return .{ .variable = tmp_name };
    }

    fn createTemporarySuffix(self: *Instructions, base: []const u8, suffix: []const u8, ty: lib.Type) lib.AllocError!Value {
        const tmp_name = try self.state.identifiers.makeUniqueSuffix(base, suffix);
        try self.state.symbols.put(tmp_name, .temporary(ty));
        return .{ .variable = tmp_name };
    }

    fn addTag(self: *Instructions, tag: Instruction.Tag) lib.AllocError!void {
        try self.list.append(self.state.gpa, .{
            .span = self.currentSpan(),
            .tag = tag,
        });
    }

    fn ret(self: *Instructions, v: Value) lib.AllocError!void {
        try self.addTag(.{ .ret = v });
    }

    fn unary(self: *Instructions, op: lib.ast.UnaryOperator, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .unary = .{ .op = op, .src = src, .dst = dst } });
    }

    fn binary(self: *Instructions, op: BinOp, lhs: Value, rhs: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .binary = .{ .op = op, .lhs = lhs, .rhs = rhs, .dst = dst } });
    }

    fn copy(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .copy = .{ .src = src, .dst = dst } });
    }

    fn store(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .store = .{ .src = src, .dst = dst } });
    }

    fn load(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .load = .{ .src = src, .dst = dst } });
    }

    fn getAddr(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .get_addr = .{ .src = src, .dst = dst } });
    }

    fn jmp(self: *Instructions, target: lib.Identifier) lib.AllocError!void {
        try self.addTag(.{ .jmp = target });
    }

    fn jz(self: *Instructions, cond: Value, target: lib.Identifier) lib.AllocError!void {
        try self.addTag(.{ .jz = .{ .cond = cond, .target = target } });
    }

    fn jnz(self: *Instructions, cond: Value, target: lib.Identifier) lib.AllocError!void {
        try self.addTag(.{ .jnz = .{ .cond = cond, .target = target } });
    }

    fn label(self: *Instructions, name: lib.Identifier) lib.AllocError!void {
        try self.addTag(.{ .label = name });
    }

    fn comment(self: *Instructions, text: []const u8) lib.AllocError!void {
        try self.addTag(.{ .comment = text });
    }

    fn call(self: *Instructions, name: lib.Identifier, args: []Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .call = .{ .name = name, .args = args, .dst = dst } });
    }

    fn signExtend(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .sign_extend = .{ .src = src, .dst = dst } });
    }

    fn truncate(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .truncate = .{ .src = src, .dst = dst } });
    }

    fn zeroExtend(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .zero_extend = .{ .src = src, .dst = dst } });
    }

    fn convert(self: *Instructions, src: Value, dst: Value) lib.AllocError!void {
        try self.addTag(.{ .convert = .{ .src = src, .dst = dst } });
    }
};

pub const Error = lib.AllocError;

pub fn lowerProgram(program: *const lib.ast.Program, state: *lib.State) Error!Program {
    var declarations = std.ArrayList(TopLevel).empty;
    errdefer declarations.deinit(state.gpa);

    for (program.declarations.items) |decl| {
        switch (decl) {
            .function => |f| {
                const lowered = try lowerFunction(f, state);
                if (lowered) |function| {
                    const top_level: TopLevel = .{ .function = function };
                    try declarations.append(state.gpa, top_level);
                }
            },
            .variable => {},
        }
    }

    var symbol_iter = state.symbols.iterator();
    while (symbol_iter.next()) |entry| {
        const symbol = entry.value_ptr;
        const name = entry.key_ptr;
        const attributes = switch (symbol.attributes) {
            .static => |s| s,
            else => continue,
        };

        const init: lib.symbols.StaticInit = switch (attributes.init) {
            .constant => |i| i,
            .pending => unreachable,
            .tentitive => switch (symbol.ty) {
                .int => .{ .int = 0 },
                .long => .{ .long = 0 },
                .uint => .{ .uint = 0 },
                .ulong => .{ .ulong = 0 },
                .float => .{ .float = 0 },
                .double => .{ .double = 0 },
                .pointer => .{ .ulong = 0 },
                .function => unreachable,
            },
            .none => continue,
        };

        try declarations.append(state.gpa, .{
            .variable = .{
                .name = name.*,
                .global = attributes.global,
                .init = init,
                .ty = symbol.ty,
            },
        });
    }

    std.mem.sortUnstable(TopLevel, declarations.items, {}, TopLevel.lessThan);

    return .{
        .declarations = declarations,
    };
}

pub fn evaluateConstantExpression(
    expr: *lib.ast.Expr,
    program: *const lib.ast.Program,
    state: *lib.State,
) eval.Error!lib.Constant {
    var instructions = Instructions.new(state);
    defer instructions.list.deinit(state.gpa);
    defer instructions.deinit();

    const result = try lowerExprAndConvert(expr, &instructions, state);
    try instructions.pushSpan(expr.span);
    try instructions.ret(result);

    var calls = std.ArrayList(lib.Identifier).empty;
    defer calls.deinit(state.gpa);
    for (instructions.list.items) |instruction| {
        switch (instruction.tag) {
            .call => |call| {
                if (!isBuiltinInstantiation(program, call.name)) {
                    try state.diagnostics.addMessage(.consteval, "function call is not a compile-time constant", instruction.span);
                    return error.Invalid;
                }
                try calls.append(state.gpa, call.name);
            },
            else => {},
        }
    }

    var environment = eval.Environment.new(state);
    defer environment.deinit();

    for (calls.items) |name| {
        if (environment.functions.contains(name)) continue;
        const function = findFunction(program, name) orelse continue;
        const lowered = try lowerFunction(function, state) orelse continue;
        try environment.functions.put(name, lowered);
    }
    defer {
        var iter = environment.functions.valueIterator();
        while (iter.next()) |function| function.body.deinit(state.gpa);
    }

    try environment.load(instructions.list.items);
    return (try environment.runAs(.initializer)) orelse error.Invalid;
}

fn findFunction(program: *const lib.ast.Program, name: lib.Identifier) ?lib.ast.FunctionDeclaration {
    for (program.declarations.items) |decl| {
        switch (decl) {
            .function => |function| {
                if (lib.Identifier.eql(function.name, name)) return function;
            },
            .variable => {},
        }
    }
    return null;
}

fn isBuiltinInstantiation(program: *const lib.ast.Program, name: lib.Identifier) bool {
    var iter = program.builtin_instantiations.map.valueIterator();
    while (iter.next()) |entry| {
        if (lib.Identifier.eql(entry.func_ident, name)) return true;
    }
    return false;
}

fn lowerFunction(function: lib.ast.FunctionDeclaration, state: *lib.State) Error!?Function {
    const body = function.body orelse return null;
    var instructions = Instructions.new(state);
    defer instructions.deinit();

    const is_global = if (state.symbols.get(function.name)) |symbol|
        symbol.attributes.isGlobal()
    else
        function.storage_class == .static;

    for (body) |block_item| {
        try lowerBlockItem(block_item, &instructions, state);
    }

    return .{
        .global = is_global,
        .body = instructions.list,
        .name = function.name,
        .params = function.params,
    };
}

fn lowerBlockItem(block_item: lib.ast.BlockItem, instructions: *Instructions, state: *lib.State) Error!void {
    switch (block_item) {
        .stmt => |s| try lowerStmt(s, instructions, state),
        .decl => |d| switch (d) {
            .variable => |v| try lowerVariable(v, instructions, state),
            .function => {},
        },
    }
}

const true_value: Value = .{ .constant = .{ .int = 1 } };
const false_value: Value = .{ .constant = .{ .int = 0 } };

const ExprResult = union(enum) { plain: Value, deref: Value };

fn lowerExprAndConvert(expr: *lib.ast.Expr, instructions: *Instructions, state: *lib.State) Error!Value {
    const result = try lowerExpr(expr, instructions, state);
    return switch (result) {
        .plain => |value| value,
        .deref => |value| {
            const dst = try instructions.createTemporary("deref", expr.ty);
            try instructions.load(value, dst);
            return dst;
        },
    };
}

fn convertValue(
    value: Value,
    src_ty: lib.Type,
    target_ty: lib.Type,
    instructions: *Instructions,
) Error!Value {
    if (target_ty.eql(src_ty)) return value;

    const dst = try instructions.createTemporary("conversion", target_ty);
    const src_size = src_ty.sizeBytes();
    const target_size = target_ty.sizeBytes();

    if (src_ty.isFloatingPoint() or target_ty.isFloatingPoint()) {
        try instructions.convert(value, dst);
    } else if (src_size == target_size) {
        try instructions.copy(value, dst);
    } else if (src_size > target_size) {
        try instructions.truncate(value, dst);
    } else if (src_ty.isSignedInteger()) {
        try instructions.signExtend(value, dst);
    } else {
        try instructions.zeroExtend(value, dst);
    }

    return dst;
}

fn lowerExpr(expr: *lib.ast.Expr, instructions: *Instructions, state: *lib.State) Error!ExprResult {
    try instructions.pushSpan(expr.span);
    defer instructions.popSpan();

    const plain = struct {
        fn plain(value: Value) ExprResult {
            return .{ .plain = value };
        }
    }.plain;

    switch (expr.tag) {
        .assignment => |a| {
            const lval = try lowerExpr(a.target, instructions, state);
            const rval = try lowerExprAndConvert(a.value, instructions, state);

            switch (lval) {
                .plain => |value| {
                    try instructions.copy(rval, value);
                    return lval;
                },
                .deref => |value| {
                    try instructions.store(rval, value);
                    return plain(rval);
                },
            }
        },
        .compound_assignment => |a| {
            const computation_ty = switch (a.op) {
                .shl, .shr => a.target.ty,
                else => a.value.ty,
            };

            const lval = try lowerExpr(a.target, instructions, state);
            const old_value = try instructions.createTemporary("compound_old_value", a.target.ty);
            switch (lval) {
                .plain => |value| try instructions.copy(value, old_value),
                .deref => |ptr| try instructions.load(ptr, old_value),
            }

            const lhs = try convertValue(old_value, a.target.ty, computation_ty, instructions);
            const rhs = try lowerExprAndConvert(a.value, instructions, state);
            const result = try instructions.createTemporary("compound_result", computation_ty);
            // fine to do, since the only operators that needs special handling at this stage are logical and and logical or,
            // which cannot be used in compound asignment.
            try instructions.binary(.fromAst(a.op.toBinary()), lhs, rhs, result);

            const converted = try convertValue(result, computation_ty, a.target.ty, instructions);
            switch (lval) {
                .plain => |value| try instructions.copy(converted, value),
                .deref => |ptr| try instructions.store(converted, ptr),
            }
            return plain(converted);
        },
        .variable => |v| return plain(.{ .variable = v }),
        .literal => |c| return plain(.{ .constant = c }),
        .unary => |u| {
            const dst = try instructions.createTemporary(@tagName(u.op), expr.ty);
            const src = try lowerExprAndConvert(u.expr, instructions, state);
            try instructions.unary(u.op, src, dst);
            return plain(dst);
        },
        .binary => |b| {
            if (b.op.isLogical()) {
                // needs to short circuit

                switch (b.op) {
                    .@"and" => {
                        const false_label = try state.identifiers.random("and_false");
                        const end_label = try state.identifiers.random("and_end");
                        const dst = try instructions.createTemporary("and_result", .int);

                        const lhs = try lowerExprAndConvert(b.lhs, instructions, state);
                        try instructions.jz(lhs, false_label);

                        const rhs = try lowerExprAndConvert(b.rhs, instructions, state);
                        try instructions.jz(rhs, false_label);

                        // if everything falls through then its true
                        try instructions.copy(true_value, dst);
                        try instructions.jmp(end_label);

                        try instructions.label(false_label);
                        try instructions.copy(false_value, dst);
                        try instructions.label(end_label);

                        return plain(dst);
                    },
                    .@"or" => {
                        const true_label = try state.identifiers.random("or_true");
                        const end_label = try state.identifiers.random("or_end");
                        const dst = try instructions.createTemporary("or_result", .int);

                        const lhs = try lowerExprAndConvert(b.lhs, instructions, state);
                        try instructions.jnz(lhs, true_label);

                        const rhs = try lowerExprAndConvert(b.rhs, instructions, state);
                        try instructions.jnz(rhs, true_label);

                        // if everything falls through then its false
                        try instructions.copy(false_value, dst);
                        try instructions.jmp(end_label);

                        try instructions.label(true_label);
                        try instructions.copy(true_value, dst);
                        try instructions.label(end_label);

                        return plain(dst);
                    },
                    else => unreachable,
                }
            } else {
                const dst = try instructions.createTemporary(@tagName(b.op), expr.ty);
                const lhs = try lowerExprAndConvert(b.lhs, instructions, state);
                const rhs = try lowerExprAndConvert(b.rhs, instructions, state);
                try instructions.binary(.fromAst(b.op), lhs, rhs, dst);
                return plain(dst);
            }
        },
        .prefix => |p| {
            const one: Value = .{ .constant = lib.Constant.fromInt(1, p.target.ty.toConstantType()) };
            switch (try lowerExpr(p.target, instructions, state)) {
                .plain => |target| {
                    try instructions.binary(.fromIncDec(p.op), target, one, target);
                    return plain(target);
                },
                .deref => |ptr| {
                    const result = try instructions.createTemporary("prefix_result", expr.ty);
                    try instructions.load(ptr, result);
                    try instructions.binary(.fromIncDec(p.op), result, one, result);
                    try instructions.store(result, ptr);
                    return plain(result);
                },
            }
        },
        .postfix => |p| {
            const one: Value = .{ .constant = lib.Constant.fromInt(1, expr.ty.toConstantType()) };
            switch (try lowerExpr(p.target, instructions, state)) {
                .plain => |target| {
                    const old_value = try instructions.createTemporary("postfix_old_value", expr.ty);
                    try instructions.copy(target, old_value);
                    try instructions.binary(.fromIncDec(p.op), target, one, target);
                    return plain(old_value);
                },
                .deref => |ptr| {
                    const old_value = try instructions.createTemporary("postfix_old_value", expr.ty);
                    const new_value = try instructions.createTemporary("postfix_new_value", expr.ty);
                    try instructions.load(ptr, old_value);
                    try instructions.binary(.fromIncDec(p.op), old_value, one, new_value);
                    try instructions.store(new_value, ptr);
                    return plain(old_value);
                },
            }
        },
        .conditional => |c| {
            const else_label = try state.identifiers.random("conditional_else");
            const end_label = try state.identifiers.random("conditional_end");
            const result = try instructions.createTemporary("conditional_result", expr.ty);

            const cond = try lowerExprAndConvert(c.cond, instructions, state);
            try instructions.jz(cond, else_label);

            const if_true = try lowerExprAndConvert(c.if_true, instructions, state);
            try instructions.copy(if_true, result);
            try instructions.jmp(end_label);

            try instructions.label(else_label);
            const if_false = try lowerExprAndConvert(c.if_false, instructions, state);
            try instructions.copy(if_false, result);

            try instructions.label(end_label);
            return plain(result);
        },
        .call => |c| {
            var args = try state.arena.alloc(Value, c.args.len);
            for (c.args, 0..) |arg, i| {
                args[i] = try lowerExprAndConvert(arg, instructions, state);
            }

            const return_type = state.symbols.get(c.name).?.ty.function.*.return_type;
            const result = try instructions.createTemporarySuffix(c.name.str, "result", return_type);

            try instructions.call(c.name, args, result);
            return plain(result);
        },
        .cast => |c| {
            const result = try lowerExprAndConvert(c.expr, instructions, state);
            return plain(try convertValue(result, c.expr.ty, c.target_type, instructions));
        },
        .addr_of => |inner| {
            const res = try lowerExpr(inner, instructions, state);
            switch (res) {
                .plain => |obj| {
                    const dst = try instructions.createTemporary("addr_of_dst", expr.ty);
                    try instructions.getAddr(obj, dst);
                    return plain(dst);
                },
                .deref => |ptr| {
                    return plain(ptr);
                },
            }
        },
        .deref => |inner| {
            const result = try lowerExprAndConvert(inner, instructions, state);
            return .{ .deref = result };
        },
        .builtin => unreachable, // removed during analysis
    }

    unreachable;
}

fn lowerStmt(stmt: *lib.ast.Stmt, instructions: *Instructions, state: *lib.State) Error!void {
    try instructions.pushSpan(stmt.span);
    defer instructions.popSpan();

    switch (stmt.tag) {
        .@"return" => |e| {
            const dst = try lowerExprAndConvert(e, instructions, state);
            try instructions.ret(dst);
        },
        .expr => |e| _ = try lowerExpr(e, instructions, state),
        .@"if" => |i| {
            const cond = try lowerExprAndConvert(i.cond, instructions, state);
            const end_label = try state.identifiers.random("if_end");

            if (i.if_false) |if_false| {
                const else_label = try state.identifiers.random("if_else");
                try instructions.jz(cond, else_label);
                try lowerStmt(i.if_true, instructions, state);
                try instructions.jmp(end_label);
                try instructions.label(else_label);
                try lowerStmt(if_false, instructions, state);
                try instructions.label(end_label);
            } else {
                try instructions.jz(cond, end_label);
                try lowerStmt(i.if_true, instructions, state);
                try instructions.label(end_label);
            }
        },
        .do_while => |w| {
            const start_label = try state.identifiers.addSuffix(w.label.str, "start");
            const continue_label = try state.identifiers.addSuffix(w.label.str, "continue");
            const break_label = try state.identifiers.addSuffix(w.label.str, "break");

            try instructions.label(start_label);
            try lowerStmt(w.body, instructions, state);
            try instructions.label(continue_label);
            const result = try lowerExprAndConvert(w.cond, instructions, state);
            try instructions.jnz(result, start_label);
            try instructions.label(break_label);
        },
        .@"while" => |w| {
            const continue_label = try state.identifiers.addSuffix(w.label.str, "continue");
            const break_label = try state.identifiers.addSuffix(w.label.str, "break");

            try instructions.label(continue_label);
            const result = try lowerExprAndConvert(w.cond, instructions, state);
            try instructions.jz(result, break_label);
            try lowerStmt(w.body, instructions, state);
            try instructions.jmp(continue_label);
            try instructions.label(break_label);
        },
        .@"for" => |f| {
            const start_label = try state.identifiers.addSuffix(f.label.str, "start");
            const continue_label = try state.identifiers.addSuffix(f.label.str, "continue");
            const break_label = try state.identifiers.addSuffix(f.label.str, "break");

            try instructions.comment("for loop");

            if (f.init != .none)
                try instructions.comment("for loop init");
            switch (f.init) {
                .decl => |v| try lowerVariable(v, instructions, state),
                .expr => |e| _ = try lowerExpr(e, instructions, state),
                .none => {},
            }

            try instructions.label(start_label);

            if (f.cond) |condition| {
                try instructions.comment("for loop condition");
                const result = try lowerExprAndConvert(condition, instructions, state);
                try instructions.jz(result, break_label);
            } else {
                try instructions.comment("no for loop condition");
            }

            try instructions.comment("for loop body");
            try lowerStmt(f.body, instructions, state);
            try instructions.label(continue_label);

            if (f.post) |post| {
                _ = try lowerExpr(post, instructions, state);
            }

            try instructions.jmp(start_label);
            try instructions.label(break_label);
        },
        .label => |l| {
            try instructions.label(l.name);
            try lowerStmt(l.stmt, instructions, state);
        },
        .goto => |name| try instructions.jmp(name),
        .compound => |block| {
            for (block) |item| {
                try lowerBlockItem(item, instructions, state);
            }
        },
        .@"break" => |name| {
            const break_label = try state.identifiers.addSuffix(name.?.str, "break");
            try instructions.jmp(break_label);
        },
        .@"continue" => |name| {
            const break_label = try state.identifiers.addSuffix(name.?.str, "continue");
            try instructions.jmp(break_label);
        },
        .case => |case| {
            try instructions.label(case.label);
            try lowerStmt(case.stmt, instructions, state);
        },
        .default_case => |case| {
            try instructions.label(case.label);
            try lowerStmt(case.stmt, instructions, state);
        },
        // TODO: binary search? jump list indexing if they are tightly packed? some fun to be had no doubt
        .@"switch" => |s| {
            const result = try lowerExprAndConvert(s.value, instructions, state);
            const is_equal = try instructions.createTemporary("switch_case_is_equal", .int);
            const break_label = try state.identifiers.addSuffix(s.label.str, "break");

            for (s.cases.items) |case| {
                const case_value: Value = .{ .constant = case.value };
                try instructions.binary(.eq, case_value, result, is_equal);
                try instructions.jnz(is_equal, case.ident);
            }

            if (s.default_case) |default| {
                try instructions.jmp(default);
            } else {
                try instructions.jmp(break_label);
            }

            try lowerStmt(s.body, instructions, state);
            try instructions.label(break_label);
        },
        .null => {},
    }
}

fn lowerVariable(variable: lib.ast.VariableDeclaration, instructions: *Instructions, state: *lib.State) Error!void {
    if (variable.init) |init| {
        if (variable.storage_class == .none) {
            try instructions.pushSpan(variable.span);
            defer instructions.popSpan();

            const out = try lowerExprAndConvert(init, instructions, state);
            try instructions.copy(out, .{ .variable = variable.name });
        }
    }
}
