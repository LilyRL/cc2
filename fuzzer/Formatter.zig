const std = @import("std");
const ast = @import("generator.zig");

const Err = std.Io.Writer.Error;

const Formatter = @This();

rng: std.Random,
arena: std.mem.Allocator,
out: *std.Io.Writer,

pub fn expr(self: Formatter, e: *const ast.Expr) Err!void {
    switch (e.*) {
        .variable => |name| try self.out.writeAll(name),
        .literal => |c| try self.constant(c),
        .cast => |cast| {
            try self.out.writeAll("(");
            try self.type(cast.target_type);
            try self.out.writeAll(")");
            try self.out.writeAll("(");
            try self.expr(cast.expr);
            try self.out.writeAll(")");
        },
        .deref => |deref| {
            try self.out.writeAll("*");
            try self.expr(deref);
        },
        .addr_of => |addr| {
            try self.out.writeAll("&");
            try self.expr(addr);
        },
        .assign => |assign| {
            try self.out.writeAll("(");
            try self.lvalue(assign.lvalue);
            try self.out.writeAll(" = ");
            try self.expr(assign.rvalue);
            try self.out.writeAll(" ");
            try self.out.writeAll(")");
        },
        .binary => |binary| {
            try self.out.writeAll("(");
            try self.expr(binary.lhs);
            try self.out.writeAll(" ");
            try self.binaryOperator(binary.op);
            try self.out.writeAll(" ");
            try self.expr(binary.rhs);
            try self.out.writeAll(")");
        },
        .unary => |unary| {
            try self.unaryOperator(unary.op);
            try self.out.writeAll("(");
            try self.expr(unary.operand);
            try self.out.writeAll(")");
        },
        .fix => |fix| {
            try self.out.writeAll("(");
            if (fix.pos == .pre) try self.fixOperator(fix.op);
            try self.expr(fix.target);
            if (fix.pos == .post) try self.fixOperator(fix.op);
            try self.out.writeAll(")");
        },
        .conditional => |cond| {
            try self.out.writeAll("((");
            try self.expr(cond.cond);
            try self.out.writeAll(") ? (");
            try self.expr(cond.if_true);
            try self.out.writeAll(") : (");
            try self.expr(cond.if_false);
            try self.out.writeAll("))");
        },
        .builtin => |builtin| {
            try self.out.writeAll("__builtin_");
            try self.out.writeAll(builtin.builtin.name());
            try self.out.writeAll("(");
            for (builtin.args, 0..) |arg, i| {
                if (i != 0) try self.out.writeAll(", ");
                try self.expr(arg);
            }
            try self.out.writeAll(")");
        },
        .call => |call| {
            try self.out.writeAll(call.name);
            try self.out.writeAll("(");
            for (call.args, 0..) |arg, i| {
                if (i != 0) try self.out.writeAll(", ");
                try self.expr(arg);
            }
            try self.out.writeAll(")");
        },
    }
}

pub fn @"type"(self: Formatter, t: ast.Type) Err!void {
    switch (t) {
        .int => try self.out.writeAll("int"),
        .uint => try self.out.writeAll("unsigned int"),
        .long => try self.out.writeAll("long"),
        .ulong => try self.out.writeAll("unsigned long"),
        .float => try self.out.writeAll("float"),
        .double => try self.out.writeAll("double"),
        .ptr => |ptr| {
            try self.type(ptr.*);
            try self.out.writeAll("*");
        },
    }
}

pub fn lvalue(self: Formatter, lv: *const ast.LValue) Err!void {
    switch (lv.*) {
        .variable => |name| try self.out.writeAll(name),
        .deref => |deref| {
            try self.out.writeAll("*");
            try self.lvalue(deref);
        },
    }
}

pub fn program(self: Formatter, body: []const *ast.Stmt) Err!void {
    try self.out.writeAll("int main(void) ");
    try self.writeBlock(body, 0);
    try self.out.writeAll("\n");
}

pub fn stmt(self: Formatter, s: *const ast.Stmt) Err!void {
    try self.stmtIndented(s, 0);
}

fn writeIndent(self: Formatter, depth: usize) Err!void {
    for (0..depth) |_| {
        try self.out.writeAll("    ");
    }
}

fn writeBlock(self: Formatter, stmts: []const *ast.Stmt, depth: usize) Err!void {
    try self.out.writeAll("{\n");
    for (stmts) |inner| {
        try self.writeIndent(depth + 1);
        try self.stmtIndented(inner, depth + 1);
        try self.out.writeAll("\n");
    }
    try self.writeIndent(depth);
    try self.out.writeAll("}");
}

fn logFunction(ty: ast.Type) ?[]const u8 {
    return switch (ty) {
        .int => "log_int",
        .uint => "log_uint",
        .long => "log_long",
        .ulong => "log_ulong",
        .float => "log_float",
        .double => "log_double",
        .ptr => null,
    };
}

fn writeDecl(self: Formatter, declaration: anytype) Err!void {
    try self.type(declaration.ty);
    try self.out.writeAll(" ");
    try self.out.writeAll(declaration.name);
    try self.out.writeAll(" = ");

    const log_fn = logFunction(declaration.ty);
    if (log_fn) |name| {
        try self.out.writeAll(name);
        try self.out.writeAll("(");
    }

    try self.expr(declaration.value);

    if (log_fn != null) {
        try self.out.writeAll(")");
    }
}

fn stmtIndented(self: Formatter, s: *const ast.Stmt, depth: usize) Err!void {
    switch (s.*) {
        .side_effects => |e| {
            try self.expr(e);
            try self.out.writeAll(";");
        },
        .ret => |ret| {
            try self.out.writeAll("return ");
            try self.expr(ret);
            try self.out.writeAll(";");
        },
        .iff => |iff| {
            try self.out.writeAll("if (");
            try self.expr(iff.cond);
            try self.out.writeAll(") ");
            try self.stmtIndented(iff.if_true, depth);
            if (iff.if_false) |if_false| {
                try self.out.writeAll(" else ");
                try self.stmtIndented(if_false, depth);
            }
        },
        .decl => |declaration| {
            try self.writeDecl(declaration);
            try self.out.writeAll(";");
        },
        .compound => |compound| {
            try self.writeBlock(compound, depth);
        },
        .@"break" => try self.out.writeAll("break;"),
        .@"continue" => try self.out.writeAll("continue;"),
        .do_while => |while_| {
            try self.out.writeAll("do ");
            try self.stmtIndented(while_.body, depth);
            try self.out.writeAll(" while (");
            try self.expr(while_.cond);
            try self.out.writeAll(");");
        },
        .@"while" => |while_| {
            try self.out.writeAll("while (");
            try self.expr(while_.cond);
            try self.out.writeAll(") ");
            try self.stmtIndented(while_.body, depth);
        },
        .@"for" => |for_| {
            try self.out.writeAll("for (");
            switch (for_.init) {
                .expr => |init_expr| try self.expr(init_expr),
                .decl => |declaration| try self.writeDecl(declaration),
            }
            try self.out.writeAll("; ");
            if (for_.cond) |cond| {
                try self.expr(cond);
            }
            try self.out.writeAll("; ");
            if (for_.post) |post| {
                try self.expr(post);
            }
            try self.out.writeAll(") ");
            try self.writeBlock(for_.body, depth);
        },
        .@"switch" => |switch_| {
            try self.out.writeAll("switch (");
            try self.expr(switch_.value);
            try self.out.writeAll(") {\n");
            for (switch_.cases) |switch_case| {
                try self.writeIndent(depth + 1);
                try self.out.writeAll("case ");
                try self.constant(switch_case.value);
                try self.out.writeAll(": {\n");
                for (switch_case.stmts) |inner| {
                    try self.writeIndent(depth + 2);
                    try self.stmtIndented(inner, depth + 2);
                    try self.out.writeAll("\n");
                }
                if (switch_case.@"break") {
                    try self.writeIndent(depth + 2);
                    try self.out.writeAll("break;\n");
                }
                try self.writeIndent(depth + 1);
                try self.out.writeAll("}\n");
            }
            if (switch_.default) |default| {
                try self.writeIndent(depth + 1);
                try self.out.writeAll("default: {\n");
                for (default) |inner| {
                    try self.writeIndent(depth + 2);
                    try self.stmtIndented(inner, depth + 2);
                    try self.out.writeAll("\n");
                }
                try self.writeIndent(depth + 1);
                try self.out.writeAll("}\n");
            }
            try self.writeIndent(depth);
            try self.out.writeAll("}");
        },
    }
}

fn abs(v: anytype) @TypeOf(v) {
    return if (v > 0) v else -v;
}

const IntFormat = enum { decimal, octal, hex };
// use a random literal format just in case it changes something. idk
fn writeInt(self: Formatter, format: IntFormat, value: anytype) Err!void {
    // i reckon the longest number we could encounter is -i64::MAX in octal, which is "-1000000000000000000000", which is 23 characters
    var format_buffer: [23]u8 = undefined;
    var written: usize = 0;

    switch (format) {
        .decimal => written = std.fmt.printInt(&format_buffer, value, 10, .lower, .{}),
        .octal => written = std.fmt.printInt(&format_buffer, value, 8, .lower, .{}),
        .hex => written = std.fmt.printInt(&format_buffer, value, 16, .lower, .{}),
    }

    try self.out.writeAll(format_buffer[0..written]);
}

pub fn constant(self: Formatter, c: ast.Constant) Err!void {
    switch (c) {
        .int, .uint, .long, .ulong => {
            const formats: []const IntFormat = &.{ .decimal, .octal, .hex };
            const format = formats[self.rng.uintLessThan(usize, formats.len)];

            const suffix = switch (c) {
                .int => "",
                .uint => "u",
                .long => "l",
                .ulong => "ul",
                else => unreachable,
            };

            const is_negative = switch (c) {
                .int => |n| n < 0,
                .long => |n| n < 0,
                else => false,
            };

            if (is_negative) {
                try self.out.writeAll("-");
            }

            switch (format) {
                .decimal => {},
                .octal => try self.out.writeAll("0"),
                .hex => try self.out.writeAll("0x"),
            }

            switch (c) {
                .int => |n| try self.writeInt(format, abs(n)),
                .uint => |n| try self.writeInt(format, n),
                .long => |n| try self.writeInt(format, abs(n)),
                .ulong => |n| try self.writeInt(format, n),
                else => unreachable,
            }

            try self.out.writeAll(suffix);
        },
        .float => |f| try self.writeFloat(f, true),
        .double => |d| try self.writeFloat(d, false),
    }
}

fn writeFloat(self: Formatter, value: anytype, comptime is_float: bool) Err!void {
    var format_buffer: [512]u8 = undefined;
    const number = std.fmt.bufPrint(&format_buffer, "{d}", .{value}) catch unreachable;

    try self.out.writeAll(number);
    if (std.mem.indexOfAny(u8, number, ".eE") == null) {
        try self.out.writeAll(".0");
    }
    if (is_float) {
        try self.out.writeAll("f");
    }
}

pub fn binaryOperator(self: Formatter, op: ast.BinaryOperator) Err!void {
    const symbol = switch (op) {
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
        .logical_and => "&&",
        .logical_or => "||",
        .eq => "==",
        .ne => "!=",
        .lt => "<",
        .le => "<=",
        .gt => ">",
        .ge => ">=",
    };

    try self.out.writeAll(symbol);
}

pub fn unaryOperator(self: Formatter, op: ast.UnaryOperator) Err!void {
    const symbol = switch (op) {
        .neg => "-",
        .bit_not => "~",
        .logical_not => "!",
    };

    try self.out.writeAll(symbol);
}

pub fn fixOperator(self: Formatter, op: ast.Expr.Fix.Op) Err!void {
    const symbol = switch (op) {
        .inc => "++",
        .dec => "--",
    };

    try self.out.writeAll(symbol);
}
