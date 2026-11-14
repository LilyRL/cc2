const std = @import("std");
const isDigit = std.ascii.isDigit;
const isAlphabetic = std.ascii.isAlphabetic;
const isWhitespace = std.ascii.isWhitespace;
const toLower = std.ascii.toLower;

const lib = @import("root.zig");
const Constant = lib.Constant;
const Identifier = lib.Identifier;
const Span = lib.Span;

pub const Error = error{ Invalid, OutOfMemory };

pub fn lex(input: []const u8, source: lib.CodeSource, state: *lib.State) Error!Lexer.TokenList {
    var lexer = Lexer.new(input, source, state);
    return lexer.run();
}

pub const Token = struct {
    span: Span,
    tag: Tag,

    pub fn fmt(self: Token, writer: anytype, state: *lib.State) lib.WriterError!void {
        try writer.print("{d:0>3}..{d:0>3}: ", .{ self.span.start, self.span.end });
        switch (self.tag) {
            .ident => |i| try writer.print("identifier({s})", .{state.identifiers.get(i).?}),
            .literal => |c| try c.fmt(writer),
            else => try writer.print("{s}", .{@tagName(self.tag)}),
        }
    }

    pub const Tag = union(enum) {
        ident: Identifier,
        literal: Constant,
        directive: struct { name: Identifier, arguements: []u8 },
        string: []u8,

        int,
        long,
        void,
        float,
        double,
        signed,
        unsigned,

        inf_float,
        inf_double,
        nan_float,
        nan_double,

        open_paren,
        close_paren,
        open_brace,
        close_brace,
        semicolon,
        tilde,
        hyphen,
        add,
        asterisk,
        slash,
        percent,
        ampersand,
        caret,
        pipe,
        lshift,
        rshift,
        bang,
        ampersand_ampersand,
        pipe_pipe,
        equal_equal,
        bang_equal,
        less_than,
        less_equal,
        greater_than,
        greater_equal,
        question_mark,
        colon,
        comma,

        equal,
        add_equal,
        sub_equal,
        mul_equal,
        div_equal,
        rem_equal,
        bit_and_equal,
        bit_xor_equal,
        bit_or_equal,
        lshift_equal,
        rshift_equal,
        increment,
        decrement,

        @"return",
        @"if",
        @"else",
        goto,
        do,
        @"while",
        @"for",
        @"switch",
        case,
        default,
        @"break",
        @"continue",
        static,
        @"extern",
    };
};

const keywords = std.StaticStringMap(Token.Tag).initComptime(.{
    .{ "float", .float },
    .{ "double", .double },
    .{ "int", .int },
    .{ "long", .long },
    .{ "signed", .signed },
    .{ "unsigned", .unsigned },
    .{ "void", .void },
    .{ "return", .@"return" },
    .{ "if", .@"if" },
    .{ "goto", .goto },
    .{ "do", .do },
    .{ "else", .@"else" },
    .{ "while", .@"while" },
    .{ "for", .@"for" },
    .{ "switch", .@"switch" },
    .{ "case", .case },
    .{ "default", .default },
    .{ "break", .@"break" },
    .{ "continue", .@"continue" },
    .{ "static", .static },
    .{ "extern", .@"extern" },
    .{ "Inf_float", .inf_float },
    .{ "Inf_double", .inf_double },
    .{ "NaN_float", .nan_float },
    .{ "NaN_double", .nan_double },
});

const operators = std.StaticStringMap(Token.Tag).initComptime(.{
    .{ "(", .open_paren },
    .{ ")", .close_paren },
    .{ "{", .open_brace },
    .{ "}", .close_brace },
    .{ ";", .semicolon },
    .{ "~", .tilde },
    .{ "-", .hyphen },
    .{ "+", .add },
    .{ "*", .asterisk },
    .{ "/", .slash },
    .{ "%", .percent },
    .{ "&", .ampersand },
    .{ "^", .caret },
    .{ "|", .pipe },
    .{ "<<", .lshift },
    .{ ">>", .rshift },
    .{ "!", .bang },
    .{ "&&", .ampersand_ampersand },
    .{ "||", .pipe_pipe },
    .{ "==", .equal_equal },
    .{ "!=", .bang_equal },
    .{ "<", .less_than },
    .{ "<=", .less_equal },
    .{ ">", .greater_than },
    .{ ">=", .greater_equal },
    .{ "?", .question_mark },
    .{ ":", .colon },
    .{ ",", .comma },

    .{ "=", .equal },
    .{ "+=", .add_equal },
    .{ "-=", .sub_equal },
    .{ "*=", .mul_equal },
    .{ "/=", .div_equal },
    .{ "%=", .rem_equal },
    .{ "&=", .bit_and_equal },
    .{ "^=", .bit_xor_equal },
    .{ "|=", .bit_or_equal },
    .{ "<<=", .lshift_equal },
    .{ ">>=", .rshift_equal },
    .{ "++", .increment },
    .{ "--", .decrement },
});

pub const Lexer = struct {
    input: []const u8,
    current: usize,
    start: usize,
    tokens: TokenList,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    identifiers: *Identifier.Interner,
    diagnostics: *lib.Diagnostics,
    code_source: lib.CodeSource,

    const Self = @This();
    const TokenList = std.ArrayList(Token);

    fn new(input: []const u8, code_source: lib.CodeSource, state: *lib.State) Self {
        return .{
            .input = input,
            .current = 0,
            .start = 0,
            .tokens = TokenList.empty,
            .gpa = state.gpa,
            .arena = state.arena,
            .identifiers = &state.identifiers,
            .diagnostics = &state.diagnostics,
            .code_source = code_source,
        };
    }

    fn pushToken(self: *Self, token: Token) lib.AllocError!void {
        try self.tokens.append(self.gpa, token);
    }

    fn run(self: *Self) Error!TokenList {
        errdefer self.tokens.deinit(self.gpa);

        while (self.next()) |char| {
            self.start = self.current - 1;
            try self.nextChar(char);
        }

        return self.tokens;
    }

    fn addDiagnostic(self: *Self, message: []const u8, span: Span) lib.AllocError!void {
        try self.diagnostics.*.addMessage(.lex, message, span);
    }

    fn printDiagnostic(self: *Self, comptime fmt: []const u8, args: anytype, span: Span) lib.AllocError!void {
        const str = try std.fmt.allocPrint(self.arena, fmt, args);
        try self.addDiagnostic(str, span);
    }

    fn unexpectedCharacter(self: *Self, char: u8) lib.AllocError!void {
        const message = try std.fmt.allocPrint(self.arena, "Unexpected character: {c}", .{char});
        try self.addDiagnostic(message, self.newSpan(self.start, self.current));
    }

    fn newSpan(self: *Self, start: usize, end: usize) Span {
        return Span.new(start, end, self.code_source);
    }

    fn currentSpan(self: *Self) Span {
        return self.newSpan(self.start, self.current);
    }

    fn currentCharSpan(self: *Self) Span {
        return self.newSpan(self.current - 1, self.current);
    }

    fn nextChar(self: *Self, char: u8) Error!void {
        if (isWhitespace(char)) {
            return;
        } else if (isIdentifierStart(char)) {
            try self.lexIdentOrKeyword();
        } else if (isDigit(char) or char == '.') {
            try self.lexNumber();
        } else if (char == '#') {
            try self.lexDirective();
        } else if (char == '"') {
            try self.lexString();
        } else if (char == '/' and self.peek() == '/') {
            self.consumeComment();
        } else if (char == '/' and self.peek() == '*') {
            try self.consumeBlockComment();
        } else {
            try self.lexOperator();
        }
    }

    fn lexIdentOrKeyword(self: *Self) Error!void {
        while (self.peek()) |c| {
            if (!isIdentifierBody(c)) break;
            self.current += 1;
        }

        const span = self.newSpan(self.start, self.current);
        const text = self.input[self.start..self.current];

        if (keywords.get(text)) |tag| {
            try self.pushToken(.{
                .span = span,
                .tag = tag,
            });
        } else {
            const ident = try self.identifiers.intern(text);
            try self.pushToken(.{
                .span = span,
                .tag = .{ .ident = ident },
            });
        }
    }

    fn lexNumber(self: *Self) Error!void {
        self.current = self.current - 1;

        if (self.current + 1 < self.input.len and self.input[self.current] == '0') {
            const base: ?u8 = switch (self.input[self.current + 1]) {
                'x', 'X' => 16,
                'o', 'O' => 8,
                'b', 'B' => 2,
                else => null,
            };

            if (base) |radix| {
                self.current += 2;
                const digits_start = self.current;
                const digit_predicate: *const fn (u8) bool = switch (radix) {
                    16 => std.ascii.isHex,
                    8 => isOctalDigit,
                    2 => isBinaryDigit,
                    else => unreachable,
                };

                self.consumeWhile(digit_predicate);
                if (self.current == digits_start) {
                    try self.addDiagnostic("expected digits after integer prefix", self.currentCharSpan());
                    return error.Invalid;
                }

                const suffix_start = self.current;
                const candidate_types = try self.consumeSuffix(false, false);
                return self.lexInteger(digits_start, suffix_start, radix, candidate_types);
            }
        }

        var is_float = false;

        self.consumeWhile(isDigit);
        if (self.isFractionSeparator()) {
            self.current += 1;
            is_float = true;
            self.consumeWhile(isDigit);
        }

        if (self.consumeOneOf(&[_]u8{ 'e', 'E' })) {
            is_float = true;
            _ = self.consumeOneOf(&[_]u8{ '+', '-' });

            if (!self.consumeAtLeast1(isDigit)) {
                try self.addDiagnostic("missing exponent", self.currentCharSpan());
                return error.Invalid;
            }

            if (self.consumeAtLeast1(isDot)) {
                try self.addDiagnostic("unexpected '.' in exponent", self.currentCharSpan());
                return error.Invalid;
            }
        }

        const suffix_start = self.current;
        const candidate_types = try self.consumeSuffix(true, is_float);

        if (is_float) {
            return self.lexFloat(suffix_start, candidate_types[0]); // always only one candidate float type
        } else {
            return self.lexInteger(self.start, suffix_start, 10, candidate_types);
        }
    }

    fn consumeSuffix(self: *Self, is_decimal: bool, is_float: bool) Error![]const Constant.Type {
        const suffix_start = self.current;
        self.consumeWhile(isIdentifierStart);
        if (self.current != suffix_start) {
            self.consumeWhile(isIdentifierBody);
        }

        const suffix = self.input[suffix_start..self.current];
        const candidate_types = classify_number(suffix, is_decimal, is_float) catch |e| switch (e) {
            error.invalid_float_suffix => {
                try self.addDiagnostic("invalid float suffix", self.newSpan(suffix_start, self.current));
                return error.Invalid;
            },
            error.invalid_int_suffix => {
                try self.addDiagnostic("invalid integer suffix", self.newSpan(suffix_start, self.current));
                return error.Invalid;
            },
            error.bad_suffix => {
                try self.addDiagnostic("bad suffix", self.newSpan(suffix_start, self.current));
                return error.Invalid;
            },
        };

        return candidate_types;
    }

    fn lexFloat(self: *Self, suffix_start: usize, ty: Constant.Type) Error!void {
        const span = self.newSpan(self.start, suffix_start);
        const text = self.input[self.start..suffix_start];

        const constant = switch (ty) {
            .float => Constant{ .float = std.fmt.parseFloat(f32, text) catch {
                try self.addDiagnostic("invalid characters in float literal", span);
                return error.Invalid;
            } },
            .double => Constant{ .double = std.fmt.parseFloat(f64, text) catch {
                try self.addDiagnostic("invalid characters in float literal", span);
                return error.Invalid;
            } },
            else => unreachable,
        };

        try self.pushToken(.{
            .span = span,
            .tag = .{ .literal = constant },
        });
    }

    fn lexInteger(self: *Self, digits_start: usize, suffix_start: usize, base: u8, candidate_types: []const Constant.Type) Error!void {
        const digits = self.input[digits_start..suffix_start];
        const magnitude = std.fmt.parseInt(u128, digits, base) catch {
            try self.addDiagnostic("integer literal is too large", self.newSpan(self.start, suffix_start));
            return error.Invalid;
        };

        const literal_span = self.newSpan(self.start, self.current);

        var constant: ?Constant = null;
        for (candidate_types) |ty| {
            if (max_value_of_type(ty) >= magnitude) {
                constant = switch (ty) {
                    .int => Constant{ .int = @intCast(magnitude) },
                    .uint => Constant{ .uint = @intCast(magnitude) },
                    .long => Constant{ .long = @intCast(magnitude) },
                    .ulong => Constant{ .ulong = @intCast(magnitude) },
                    else => unreachable,
                };
                break;
            }
        }

        if (constant == null) {
            try self.addDiagnostic("integer literal is too large for any type", literal_span);
            return error.Invalid;
        }

        try self.pushToken(.{ .span = literal_span, .tag = .{ .literal = constant.? } });
    }

    fn lexDirective(self: *Self) Error!void {
        if (!self.isAtStartOfLine()) {
            try self.addDiagnostic("directive must be at the start of a line", self.currentCharSpan());
            return error.Invalid;
        }

        self.skipWhitespace();
        if (self.peek()) |c| {
            if (c != '\n' and c != '\r' and !isIdentifierStart(c)) {
                try self.addDiagnostic("expected directive name", self.newSpan(self.current, self.current + 1));
                return error.Invalid;
            }
        }

        const name_start = self.current;
        self.consumeWhile(isIdentifierBody);
        const text = self.input[name_start..self.current];
        const ident = try self.identifiers.intern(text);

        var arguements_buffer = std.ArrayList(u8).empty;
        defer arguements_buffer.deinit(self.gpa);

        while (self.peek()) |c| {
            if (c == '\n') break;

            if (c == '\\') {
                if (self.doublePeek()) |next_char| {
                    if (next_char == '\n') {
                        self.current += 2;
                        continue;
                    }

                    if (next_char == '\r' and self.current + 2 < self.input.len and self.input[self.current + 2] == '\n') {
                        self.current += 3;
                        continue;
                    }
                }

                try arguements_buffer.append(self.gpa, c);
                self.current += 1;
                continue;
            }

            if (c == '/' and self.doublePeek() != null and self.doublePeek().? == '/') {
                try arguements_buffer.append(self.gpa, ' ');
                self.current += 2;
                self.consumeComment();
                continue;
            }

            if (c == '/' and self.doublePeek() != null and self.doublePeek().? == '*') {
                try arguements_buffer.append(self.gpa, ' ');
                self.current += 2;
                try self.consumeBlockComment();
                continue;
            }

            try arguements_buffer.append(self.gpa, c);
            self.current += 1;
        }

        const span = self.newSpan(self.start, self.current);
        const arguements = try self.arena.dupe(u8, arguements_buffer.items);
        try self.pushToken(.{ .span = span, .tag = .{ .directive = .{ .name = ident, .arguements = arguements } } });
    }

    fn skipWhitespace(self: *Self) void {
        while (self.peek()) |c| {
            if (c == ' ' or c == '\t') {
                self.current += 1;
            } else {
                break;
            }
        }
    }

    fn isAtStartOfLine(self: *Self) bool {
        var i = self.start;
        while (i > 0) {
            i -= 1;
            switch (self.input[i]) {
                ' ', '\t', '\r' => {},
                '\n' => return true,
                else => return false,
            }
        }
        return true;
    }

    fn lexString(self: *Self) Error!void {
        var out = std.ArrayList(u8).empty;
        defer out.deinit(self.gpa);

        while (self.peek()) |c| {
            if (c == '"') {
                self.current += 1;
                const text = try self.arena.alloc(u8, out.items.len);
                std.mem.copyForwards(u8, text, out.items);
                const span = self.newSpan(self.start, self.current);
                try self.pushToken(.{ .span = span, .tag = .{ .string = text } });
                return;
            } else if (c == '\n') {
                try self.addDiagnostic("unterminated string literal", self.currentCharSpan());
                return error.Invalid;
            } else if (c == '\\') {
                if (self.current + 1 >= self.input.len) {
                    try self.addDiagnostic("unterminated string literal", self.currentCharSpan());
                    return error.Invalid;
                }

                switch (self.input[self.current + 1]) {
                    'x' => {
                        self.current += 2;
                        const value = try self.consumeHexDigits(u8, 2);
                        try out.append(self.gpa, value);
                    },
                    'u' => {
                        self.current += 2;
                        const value = try self.consumeHexDigits(u16, 4);
                        var buf: [2]u8 = undefined;

                        _ = std.unicode.utf8Encode(value, &buf) catch |e| switch (e) {
                            error.Utf8CannotEncodeSurrogateHalf => {
                                try self.addDiagnostic("invalid unicode escape sequence. cannot encode surrogate half", self.currentCharSpan());
                                return error.Invalid;
                            },
                            error.CodepointTooLarge => {
                                try self.addDiagnostic("unicode codepoint is too large", self.currentCharSpan());
                                return error.Invalid;
                            },
                        };

                        try out.appendSlice(self.gpa, &buf);
                    },
                    'U' => {
                        self.current += 2;
                        const value = try self.consumeHexDigits(u32, 8);
                        var buf: [4]u8 = undefined;

                        _ = std.unicode.utf8Encode(@intCast(value), &buf) catch |e| switch (e) {
                            error.Utf8CannotEncodeSurrogateHalf => {
                                try self.addDiagnostic("invalid unicode escape sequence. cannot encode surrogate half", self.currentCharSpan());
                                return error.Invalid;
                            },
                            error.CodepointTooLarge => {
                                try self.addDiagnostic("unicode codepoint is too large", self.currentCharSpan());
                                return error.Invalid;
                            },
                        };

                        try out.appendSlice(self.gpa, &buf);
                    },
                    else => {
                        const char_to_add: u8 = switch (self.input[self.current + 1]) {
                            'a' => 7,
                            'b' => 8,
                            'e' => 0x1B,
                            'f' => 0x0C,
                            'n' => '\n',
                            'r' => '\r',
                            't' => '\t',
                            'v' => 0x0B,
                            '\\' => '\\',
                            '\'' => '\'',
                            '"' => '"',
                            '?' => '?',
                            else => {
                                try self.addDiagnostic("invalid escape sequence", self.currentCharSpan());
                                return error.Invalid;
                            },
                        };

                        self.current += 2;
                        try out.append(self.gpa, char_to_add);
                    },
                }
            } else {
                try out.append(self.gpa, c);
                self.current += 1;
            }
        }

        try self.addDiagnostic("unterminated string literal", self.currentCharSpan());
        return error.Invalid;
    }

    fn consumeHexDigits(self: *Self, T: type, comptime n: usize) Error!T {
        var hex_digits: [n]u8 = undefined;
        for (0..n) |i| {
            if (self.peek()) |digit| {
                if (std.ascii.isHex(digit)) {
                    hex_digits[i] = digit;
                    self.current += 1;
                } else {
                    try self.diagnostics.*.addMessage(.lex, "expected hex digit", self.currentCharSpan());
                    return Error.Invalid;
                }
            } else {
                try self.diagnostics.*.addMessage(.lex, "expected hex digit", self.currentCharSpan());
                return Error.Invalid;
            }
        }

        return std.fmt.parseInt(T, hex_digits[0..], 16) catch {
            @panic("This should never happen, since we have only consumed hex digits");
        };
    }

    fn lexOperator(self: *Self) Error!void {
        inline for (1..4) |n| {
            const length = 4 - n;
            if (self.operatorAt(length)) |tag| {
                self.current = self.start + length;
                try self.pushToken(.{ .span = self.newSpan(self.start, self.current), .tag = tag });
                return;
            }
        }

        self.current = self.start + 1;
        try self.unexpectedCharacter(self.input[self.start]);
        return error.Invalid;
    }

    fn operatorAt(self: *Self, comptime length: usize) ?Token.Tag {
        const text = self.input[self.start..@min(self.start + length, self.input.len)];
        return operators.get(text);
    }

    fn consumeBlockComment(self: *Self) Error!void {
        self.current += 1;
        while (self.peek()) |c| {
            if (c == '*' and self.doublePeek() == '/') {
                self.current += 2;
                return;
            }
            self.current += 1;
        }

        try self.addDiagnostic("unterminated block comment", self.currentCharSpan());
        return error.Invalid;
    }

    fn consumeComment(self: *Self) void {
        while (self.peek()) |c| {
            if (c == '\n') {
                return;
            }
            self.current += 1;
        }
    }

    fn consumeChar(self: *Self, expected: u8) bool {
        if (self.peek()) |c| {
            if (c == expected) {
                self.current += 1;
                return true;
            }
        }
        return false;
    }

    fn consumeOneOf(self: *Self, expected: []const u8) bool {
        if (self.peek()) |c| {
            for (expected) |e| {
                if (c == e) {
                    self.current += 1;
                    return true;
                }
            }
        }
        return false;
    }

    fn consumeWhile(self: *Self, predicate: *const fn (u8) bool) void {
        while (self.peek()) |c| {
            if (!predicate(c)) break;
            self.current += 1;
        }
    }

    fn consumeAtLeast1(self: *Self, predicate: *const fn (u8) bool) bool {
        var consumed = false;
        while (self.peek()) |c| {
            if (!predicate(c)) break;
            self.current += 1;
            consumed = true;
        }
        return consumed;
    }

    fn peek(self: *Self) ?u8 {
        if (self.current >= self.input.len) {
            return null;
        }
        return self.input[self.current];
    }

    fn doublePeek(self: *Self) ?u8 {
        if (self.current + 1 >= self.input.len) {
            return null;
        }
        return self.input[self.current + 1];
    }

    fn isFractionSeparator(self: *Self) bool {
        return self.current < self.input.len and
            self.input[self.current] == '.';
    }

    fn next(self: *Self) ?u8 {
        if (self.current >= self.input.len) {
            return null;
        }
        const c = self.input[self.current];
        self.current += 1;
        return c;
    }
};

fn isIdentifierStart(c: u8) bool {
    return isAlphabetic(c) or c == '_';
}

fn isIdentifierBody(c: u8) bool {
    return isIdentifierStart(c) or isDigit(c);
}

fn isDot(c: u8) bool {
    return c == '.';
}

fn isOctalDigit(c: u8) bool {
    return c >= '0' and c <= '7';
}

fn isBinaryDigit(c: u8) bool {
    return c == '0' or c == '1';
}

const NumLiteralError = error{
    bad_suffix,
    invalid_float_suffix,
    invalid_int_suffix,
};

const NumSuffix = enum {
    none,
    long,
    unsigned,
    unsigned_long,
    float,

    fn parse(suffix: []const u8) NumLiteralError!NumSuffix {
        var has_l = false;
        var has_u = false;
        var has_f = false;

        for (suffix) |c| {
            switch (toLower(c)) {
                'l' => {
                    if (has_l) return NumLiteralError.bad_suffix;
                    has_l = true;
                },
                'u' => {
                    if (has_u) return NumLiteralError.bad_suffix;
                    has_u = true;
                },
                'f' => {
                    if (has_f) return NumLiteralError.bad_suffix;
                    has_f = true;
                },
                else => return NumLiteralError.bad_suffix,
            }
        }

        if (has_f) {
            if (has_l or has_u) return NumLiteralError.bad_suffix;
            return .float;
        } else if (!has_l and !has_u) {
            return .none;
        } else if (has_l and !has_u) {
            return .long;
        } else if (!has_l and has_u) {
            return .unsigned;
        } else if (has_l and has_u) {
            return .unsigned_long;
        } else {
            unreachable;
        }
    }
};

fn literal_type_candidates(suffix: NumSuffix, is_decimal: bool, is_float: bool) NumLiteralError![]const Constant.Type {
    if (is_float) {
        switch (suffix) {
            .float => return &[_]Constant.Type{.float},
            .none => return &[_]Constant.Type{.double},
            else => return error.invalid_float_suffix,
        }
    } else {
        switch (suffix) {
            .none => if (is_decimal) {
                return &[_]Constant.Type{ .int, .long };
            } else {
                return &[_]Constant.Type{ .int, .uint, .long, .ulong };
            },
            .unsigned => return &[_]Constant.Type{ .uint, .ulong },
            .long => return &[_]Constant.Type{.long},
            .unsigned_long => return &[_]Constant.Type{.ulong},
            .float => return error.invalid_int_suffix,
        }
    }
}

fn max_value_of_type(t: Constant.Type) u128 {
    const m = std.math.maxInt;

    switch (t) {
        .int => return @intCast(m(i32)),
        .uint => return @intCast(m(u32)),
        .long => return @intCast(m(i64)),
        .ulong => return @intCast(m(u64)),
        .float, .double => unreachable,
    }
}

fn classify_number(suffix: []const u8, is_decimal: bool, is_float: bool) NumLiteralError![]const Constant.Type {
    const parsed_suffix = try NumSuffix.parse(suffix);
    return literal_type_candidates(parsed_suffix, is_decimal, is_float);
}
