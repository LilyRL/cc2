const std = @import("std");
const lib = @import("root.zig");
const Stage = lib.Diagnostic.Stage;

const Token = lib.Token;
const Identifier = lib.Identifier;

const Error = error{ Invalid, OutOfMemory };

const Self = @This();

tokens: []const Token,
i: usize,
diagnostics: *lib.Diagnostics,
arena: std.mem.Allocator,
stage: Stage,

pub fn new(tokens: []const Token, diagnostics: *lib.Diagnostics, arena: std.mem.Allocator, state: Stage) Self {
    return .{
        .tokens = tokens,
        .i = 0,
        .diagnostics = diagnostics,
        .stage = state,
        .arena = arena,
    };
}

pub fn next(self: *Self) ?Token {
    if (self.i >= self.tokens.len) return null;
    const token = self.tokens[self.i];
    self.i += 1;
    return token;
}

pub fn advance(self: *Self) void {
    if (self.i < self.tokens.len) {
        self.i += 1;
    } else {
        @panic("attempted to advance past end of tokens");
    }
}

pub fn peek(self: *Self) ?Token {
    if (self.i >= self.tokens.len) return null;
    return self.tokens[self.i];
}

pub fn last(self: *Self) ?Token {
    if (self.i == 0) return null;
    return self.tokens[self.i - 1];
}

pub fn lastSpan(self: *Self) lib.Span {
    if (self.i == 0) return self.bofSpan();
    return self.tokens[self.i - 1].span;
}

pub fn currentSpan(self: *Self) lib.Span {
    if (self.peek()) |curr| return curr.span;
    return self.eofSpan();
}

pub fn currentCharSpan(self: *Self) lib.Span {
    const token = self.peek() orelse self.last() orelse return lib.Span.dummy();
    const span = token.span;
    return lib.Span.new(span.end - 1, span.end, span.source);
}

pub fn peekOrError(self: *Self) Error!Token {
    return self.peek() orelse {
        try self.addDiagnostic("unexpected end of input", self.eofSpan());
        return Error.Invalid;
    };
}

pub fn goBack(self: *Self) void {
    if (self.i > 0) {
        self.i -= 1;
    }
}

pub fn prev(self: *Self) Token {
    return self.tokens[self.i - 1];
}

pub fn doublePeek(self: *Self) ?Token {
    if (self.i + 1 >= self.tokens.len) return null;
    return self.tokens[self.i + 1];
}

pub fn doublePeekOrError(self: *Self) Error!Token {
    return self.doublePeek() orelse {
        try self.addDiagnostic("unexpected end of input", self.eofSpan());
        return Error.Invalid;
    };
}

pub fn consumeIfPresent(self: *Self, tag: Token.Tag) bool {
    if (self.peek()) |peeked| {
        if (std.meta.activeTag(peeked.tag) == std.meta.activeTag(tag)) {
            _ = self.next();
            return true;
        }
    }

    return false;
}

pub fn consume(self: *Self, expected: Token.Tag) Error!void {
    if (self.peek()) |peeked| {
        if (std.meta.activeTag(peeked.tag) == std.meta.activeTag(expected)) {
            _ = self.next();
        } else {
            try self.addExpectedTokenDiagnostic(expected);
            return Error.Invalid;
        }
    } else {
        try self.addDiagnostic("enexpected end of input", self.currentSpan());
        return Error.Invalid;
    }
}

pub fn consumeIdent(self: *Self) Error!Identifier {
    const token = try self.peekOrError();
    switch (token.tag) {
        .ident => |ident| {
            _ = self.next();
            return ident;
        },
        else => {
            // SAFETY: value of ident is never read
            try self.addExpectedTokenDiagnostic(.{ .ident = undefined });
            return Error.Invalid;
        },
    }
}

pub fn consumeLiteral(self: *Self) Error!lib.Constant {
    const token = try self.nextOrError();
    switch (token.tag) {
        .literal => |lit| return lit,
        .inf_double => return .{ .double = std.math.inf(f64) },
        .inf_float => return .{ .float = std.math.inf(f32) },
        .nan_double => return .{ .double = std.math.nan(f64) },
        .nan_float => return .{ .float = std.math.nan(f32) },
        else => {
            try self.addDiagnostic("unexpected token, expected constant", token.span);
            return Error.Invalid;
        },
    }
}

pub fn nextOrError(self: *Self) Error!Token {
    return self.next() orelse {
        try self.addDiagnostic("unexpected end of input", self.eofSpan());
        return Error.Invalid;
    };
}

pub fn consumeString(self: *Self) Error![]const u8 {
    const token = try self.peekOrError();
    switch (token.tag) {
        .string => |string| {
            _ = self.next();
            return string;
        },
        else => {
            // SAFETY: value of string is never read
            self.addExpectedTokenDiagnostic(.{ .string = undefined });
            return Error.Invalid;
        },
    }
}

fn eofSpan(self: *Self) lib.Span {
    if (self.tokens.len == 0) return lib.Span.dummy();
    const final_span = self.tokens[self.tokens.len - 1].span;
    return lib.Span{
        .source = final_span.source,
        .start = final_span.end - 1,
        .end = final_span.end,
    };
}

fn bofSpan(self: *Self) lib.Span {
    if (self.tokens.len == 0) return lib.Span.dummy();
    const first_span = self.tokens[0].span;
    return lib.Span{
        .source = first_span.source,
        .start = first_span.start,
        .end = first_span.start + 1,
    };
}

fn addExpectedTokenDiagnostic(self: *Self, expected: Token.Tag) Error!void {
    const message = std.fmt.allocPrint(self.arena, "unexpected token, expected: {s}", .{@tagName(expected)}) catch return;
    const span = self.currentSpan();
    try self.addDiagnostic(message, span);
}

pub fn addDiagnostic(self: *Self, message: []const u8, span: lib.Span) Error!void {
    try self.diagnostics.add(.{
        .stage = self.stage,
        .span = span,
        .message = message,
        .labels = &.{},
    });
}
