const std = @import("std");
const lib = @import("../root.zig");

// const expr = @import("expr.zig");

const strcmp = lib.utils.strcmp;
const Token = lib.Token;

pub const Error = error{ OutOfMemory, Invalid } || std.Io.Reader.Error || std.Io.File.OpenError || std.Io.File.LengthError;

pub const CodeSource = struct {
    file_id: lib.FileId,
    is_generated: bool,

    pub fn file(file_id: lib.FileId) CodeSource {
        return .{
            .file_id = file_id,
            .is_generated = false,
        };
    }
};

pub fn preprocessTokens(tokens: []const Token, state: *lib.State, io: std.Io) Error!std.ArrayList(Token) {
    var preprocessor = try Preprocessor.new(state, io);
    defer preprocessor.deinit();
    try preprocessor.loadTokens(tokens);
    try preprocessor.run();

    return preprocessor.out;
}

const Directive = enum {
    include,
    define,
    undef,
    @"if",
    elif,
    @"else",
    endif,
    ifdef,
    ifndef,
    @"error",
    pragma,
    null,
};

pub const Macro = struct {
    const FormatSegment = union(enum) {
        tokens: []Token,
        argument: usize,
    };

    name: lib.Identifier,
    // we must distinguish between F and F()
    is_function_like: bool,
    format: []FormatSegment,
    // number of times each argument is used in body
    argument_counts: []usize,
    // sum of text format segments, for preallocation
    size_without_arguments: usize,

    fn numArguments(self: *const Macro) usize {
        return self.argument_counts.len;
    }

    // in tokens
    fn sizeWithArguments(self: *const Macro, arguments: []const []const Token) usize {
        std.debug.assert(arguments.len == self.numArguments());

        var size = self.size_without_arguments;
        for (arguments, 0..) |arg, i| {
            size += arg.len * self.argument_counts[i];
        }

        return size;
    }

    fn expand(self: *const Macro, alloc: std.mem.Allocator, arguments: []const []const Token) lib.AllocError![]Token {
        const out = try alloc.alloc(Token, self.sizeWithArguments(arguments));
        var i: usize = 0;

        for (self.format) |seg| {
            const tokens = switch (seg) {
                .tokens => |t| t,
                .argument => |n| arguments[n],
            };

            std.mem.copyForwards(Token, out[i..], tokens);
            i += tokens.len;
        }

        return out;
    }

    fn fromBody(alloc: std.mem.Allocator, name: lib.Identifier, parser: *lib.utils.TokenConsumer, param_names: []const lib.Identifier, is_function_like: bool) !Macro {
        var size_without_arguments: usize = 0;
        var format = std.ArrayList(FormatSegment).empty;

        var argument_counts = try alloc.alloc(usize, param_names.len);
        @memset(argument_counts, 0);

        var index_after_last_macro: usize = parser.i;

        const flush = struct {
            fn call(a: std.mem.Allocator, b: []const Token, start: *usize, end: usize, fmt: *std.ArrayList(FormatSegment), size: *usize) !void {
                if (end - start.* != 0) {
                    const current_run = b[start.*..end];
                    const tokens = try a.dupe(Token, current_run);
                    try fmt.append(a, .{ .tokens = tokens });
                    size.* += tokens.len;
                    start.* = end + 1;
                }
            }
        }.call;

        while (parser.next()) |token| {
            switch (token.tag) {
                .ident => |ident| {
                    for (param_names, 0..) |arg_name, arg_idx| {
                        if (arg_name.id == ident.id) {
                            try flush(alloc, parser.tokens, &index_after_last_macro, parser.i - 1, &format, &size_without_arguments);
                            try format.append(alloc, .{ .argument = arg_idx });
                            argument_counts[arg_idx] += 1;
                            break;
                        }
                    }
                },
                else => {},
            }
        }

        try flush(alloc, parser.tokens, &index_after_last_macro, parser.tokens.len, &format, &size_without_arguments);

        return .{
            .name = name,
            .format = try format.toOwnedSlice(alloc),
            .argument_counts = argument_counts,
            .size_without_arguments = size_without_arguments,
            .is_function_like = is_function_like,
        };
    }

    fn deinit(self: *Macro, alloc: std.mem.Allocator) void {
        for (self.format) |segment| {
            switch (segment) {
                .tokens => |tokens| alloc.free(tokens),
                .argument => {},
            }
        }

        alloc.free(self.format);
        alloc.free(self.argument_counts);
    }
};

const CondFrame = struct { active: bool, branch_taken: bool, saw_else: bool };

const Preprocessor = struct {
    state: *lib.State,
    io: std.Io,

    stack: std.ArrayList(Token),
    cond_stack: std.ArrayList(CondFrame),
    out: std.ArrayList(Token),
    macros: std.AutoHashMap(lib.Identifier, Macro),

    directive_map: std.AutoHashMap(lib.Identifier, Directive),
    // for #pragma once
    included_files: std.AutoHashMap(lib.FileId, void),
    max_include_depth: usize,
    gpa: std.mem.Allocator,

    fn new(state: *lib.State, io: std.Io) lib.AllocError!Preprocessor {
        return .{
            .state = state,
            .io = io,
            .stack = std.ArrayList(Token).empty,
            .cond_stack = std.ArrayList(CondFrame).empty,
            .out = std.ArrayList(Token).empty,
            .macros = std.AutoHashMap(lib.Identifier, Macro).init(state.gpa),
            .directive_map = try Preprocessor.createDirectiveMap(state),
            .included_files = std.AutoHashMap(lib.FileId, void).init(state.gpa),
            .max_include_depth = 64,
            .gpa = state.gpa,
        };
    }

    fn createDirectiveMap(state: *lib.State) lib.AllocError!std.AutoHashMap(lib.Identifier, Directive) {
        var map = std.AutoHashMap(lib.Identifier, Directive).init(state.gpa);

        try map.put(try state.identifiers.intern("include"), Directive.include);
        try map.put(try state.identifiers.intern("define"), Directive.define);
        try map.put(try state.identifiers.intern("undef"), Directive.undef);
        try map.put(try state.identifiers.intern("if"), Directive.@"if");
        try map.put(try state.identifiers.intern("elif"), Directive.elif);
        try map.put(try state.identifiers.intern("else"), Directive.@"else");
        try map.put(try state.identifiers.intern("endif"), Directive.endif);
        try map.put(try state.identifiers.intern("ifdef"), Directive.ifdef);
        try map.put(try state.identifiers.intern("ifndef"), Directive.ifndef);
        try map.put(try state.identifiers.intern("error"), Directive.@"error");
        try map.put(try state.identifiers.intern("pragma"), Directive.pragma);
        try map.put(try state.identifiers.intern(""), Directive.null);

        return map;
    }

    fn loadTokens(self: *Preprocessor, tokens: []const Token) Error!void {
        var iter = std.mem.reverseIterator(tokens);
        while (iter.next()) |token| {
            try self.stack.append(self.gpa, token);
        }
    }

    fn deinit(self: *Preprocessor) void {
        var value_iter = self.macros.valueIterator();
        while (value_iter.next()) |macro| {
            macro.deinit(self.gpa);
        }

        self.stack.deinit(self.gpa);
        self.macros.deinit();
        self.directive_map.deinit();
        self.included_files.deinit();
    }

    fn run(self: *Preprocessor) Error!void {
        while (self.stack.pop()) |token| {
            switch (token.tag) {
                .directive => |d| {
                    try self.handleDirective(d.name, d.arguements, token.span);
                },
                .ident => |i| {
                    if (self.isActive()) {
                        if (self.macros.get(i)) |macro| {
                            try self.handleMacro(macro, token.span);
                        } else {
                            try self.out.append(self.gpa, token);
                        }
                    }
                },
                else => {
                    if (self.isActive()) {
                        try self.out.append(self.gpa, token);
                    }
                },
            }
        }
    }

    fn evaluateCondition(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!bool {
        _ = self;
        _ = args;
        _ = directive_span;
        @panic("TODO!!!");
        // const tokens = try lib.lex(args, directive_span.source, self.state);

        // var expanded = std.ArrayList(Token).empty;
        // defer expanded.deinit(self.gpa);
        // try self.expandCondition(tokens.items, &expanded);

        // var parser = expr.Parser.init(expanded.items, self.state, directive_span);
        // const parsed = try parser.parse();
        // const value = expr.evaluate(parsed, &self.state.diagnostics);
        // return value.truthy();
    }

    fn expandCondition(
        self: *Preprocessor,
        input: []const Token,
        out: *std.ArrayList(Token),
    ) Error!void {
        var i: usize = 0;

        while (i < input.len) {
            const token = input[i];

            switch (token.tag) {
                .ident => |id| {
                    if (id == self.state.identifiers.intern("defined")) {
                        const name, const span = try self.consumeDefined(input, &i);
                        const value: i64 = if (self.macros.contains(name)) 1 else 0;

                        try out.append(self.gpa, .{
                            .span = span,
                            .tag = .{ .literal = .{ .long = value } },
                        });
                        continue;
                    }

                    if (self.macros.get(id)) |macro| {
                        try self.expandMacroForCondition(macro, input, &i, out);
                        continue;
                    }

                    try out.append(self.gpa, .{ .tag = .{ .literal = .{ .int = 0 } }, .span = token.span });
                    i += 1;
                },

                else => {
                    try out.append(self.gpa, token);
                    i += 1;
                },
            }
        }
    }

    fn consumeDefined(
        self: *Preprocessor,
        tokens: []const Token,
        i: *usize,
    ) Error!struct { lib.Identifier, lib.Span } {
        const start = tokens[i.*].span;
        i.* += 1;

        const parenthesized = i.* < tokens.len and tokens[i.*].tag == .open_paren;
        if (parenthesized) i.* += 1;

        if (i.* >= tokens.len or tokens[i.*].tag != .ident) {
            try self.state.diagnostics.addMessage(
                .preprocess,
                "expected identifier after defined",
                start,
            );
            return Error.Invalid;
        }

        const name = tokens[i.*].tag.ident;
        i.* += 1;

        if (parenthesized) {
            if (i.* >= tokens.len or tokens[i.*].tag != .close_paren) {
                try self.state.diagnostics.addMessage(
                    .preprocess,
                    "expected ')' after defined operand",
                    start,
                );
                return Error.Invalid;
            }
            i.* += 1;
        }

        return .{
            name,
            lib.Span.new(start.start, tokens[i.* - 1].span.end, start.source),
        };
    }

    fn isActive(self: *const Preprocessor) bool {
        if (self.cond_stack.last()) |top| {
            return top.active;
        } else {
            return true;
        }
    }

    fn isParentActive(self: *const Preprocessor) bool {
        if (self.cond_stack.items.len >= 2) {
            return self.cond_stack.items[self.cond_stack.items.len - 2].active;
        } else {
            return true;
        }
    }

    fn handleDirective(self: *Preprocessor, name: lib.Identifier, args: []const u8, span: lib.Span) Error!void {
        const directive = self.directive_map.get(name) orelse {
            try self.state.diagnostics.addMessage(.preprocess, "unknown directive", span);
            return Error.Invalid;
        };

        switch (directive) {
            .include => if (self.isActive()) try self.handleInclude(args, span),
            .@"if" => try self.handleIf(args, span),
            .ifdef => try self.handleIfDef(args, span, false),
            .ifndef => try self.handleIfDef(args, span, true),
            .elif => try self.handleElif(args, span),
            .@"else" => try self.handleElse(args, span),
            .endif => try self.handleEndif(args, span),
            .define => if (self.isActive()) try self.handleDefine(args, span),
            .undef => if (self.isActive()) try self.handleUndef(args, span),
            .@"error" => if (self.isActive()) try self.handleError(args, span),
            .pragma, .null => {},
        }
    }

    fn handleDefine(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        const macro = try self.parseMacro(args, directive_span);
        try self.macros.put(macro.name, macro);
    }

    fn handleUndef(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        const ident = try self.parseIdentifier(args, directive_span);
        _ = self.macros.remove(ident);
    }

    fn handleIf(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        const condition_met = try self.evaluateCondition(args, directive_span);

        try self.cond_stack.append(self.gpa, .{
            .active = condition_met and self.isActive(),
            .branch_taken = condition_met,
            .saw_else = false,
        });
    }

    fn handleIfDef(self: *Preprocessor, args: []const u8, directive_span: lib.Span, invert: bool) Error!void {
        const ident = try self.parseIdentifier(args, directive_span);

        var condition_met = self.macros.contains(ident);
        if (invert)
            condition_met = !condition_met;

        try self.cond_stack.append(self.gpa, .{
            .active = self.isActive() and condition_met,
            .branch_taken = condition_met,
            .saw_else = false,
        });
    }

    fn handleElif(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        const frame = self.cond_stack.lastPtr() orelse {
            try self.state.diagnostics.addMessage(.preprocess, "unmatched #elif", directive_span);
            return Error.Invalid;
        };

        if (frame.saw_else) {
            try self.state.diagnostics.addMessage(.preprocess, "#elif after #else", directive_span);
            return Error.Invalid;
        }

        const condition_met = try self.evaluateCondition(args, directive_span);
        const parent_active = self.isParentActive();

        frame.active = condition_met and parent_active and !frame.branch_taken;
    }

    fn handleElse(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        try self.assertEmptyArgs(args, directive_span);

        const frame = self.cond_stack.lastPtr() orelse {
            try self.state.diagnostics.addMessage(.preprocess, "unmatched #else", directive_span);
            return Error.Invalid;
        };

        if (frame.saw_else) {
            try self.state.diagnostics.addMessage(.preprocess, "multiple #else branches in the same conditional", directive_span);
            return Error.Invalid;
        }

        frame.saw_else = true;
        const parent_active = self.isParentActive();
        frame.active = parent_active and !frame.branch_taken;
    }

    fn handleEndif(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        try self.assertEmptyArgs(args, directive_span);

        _ = self.cond_stack.pop() orelse {
            try self.state.diagnostics.addMessage(.preprocess, "unmatched #endif", directive_span);
            return Error.Invalid;
        };
    }

    fn handleInclude(self: *Preprocessor, arguements: []const u8, directive_span: lib.Span) Error!void {
        const path = try self.parseQuoted(arguements, directive_span);

        const file = try self.state.openFile(path, self.io);
        var tokens = try self.state.lex(file);
        defer tokens.deinit(self.gpa);

        if (tokens.items.len >= 2) {
            const t0 = tokens.items[0];
            const t1 = tokens.items[1];

            const is_pragma_once = blk: {
                if (t0.tag == .directive) {
                    const maybe_pragma = t0.tag.directive;
                    if (self.directive_map.get(maybe_pragma.name) == .pragma) {
                        if (t1.tag == .ident) {
                            const ident_id = t1.tag.ident.id;
                            break :blk ident_id == (try self.state.identifiers.intern("once")).id;
                        }
                    }
                }
                break :blk false;
            };

            if (is_pragma_once and self.included_files.contains(file)) {
                return;
            }
        }

        try self.included_files.put(file, {});
        try self.loadTokens(tokens.items);
    }

    fn handleMacro(self: *Preprocessor, macro: Macro, ident_span: lib.Span) Error!void {
        var span = ident_span;
        var arguments = std.ArrayList([]Token).empty;
        defer arguments.deinit(self.gpa);

        if (self.peek()) |peeked| {
            if (peeked.tag == .open_paren) {
                _ = self.stack.pop();

                var argument_buffer = std.ArrayList(Token).empty;
                defer argument_buffer.deinit(self.gpa);

                var depth: usize = 1;
                while (self.stack.pop()) |token| {
                    if (token.tag == .close_paren) {
                        depth -= 1;

                        if (depth == 0) {
                            break;
                        }
                    } else if (token.tag == .open_paren) {
                        depth += 1;
                    } else if (token.tag == .comma) {
                        if (depth == 1) {
                            try arguments.append(self.gpa, try argument_buffer.toOwnedSlice(self.gpa));
                            argument_buffer.clearRetainingCapacity();
                            continue;
                        }
                    } else {
                        try argument_buffer.append(self.gpa, token);
                    }

                    span.end = token.span.end;
                }

                if (depth == 0) {
                    if (argument_buffer.items.len != 0) {
                        try arguments.append(self.gpa, try argument_buffer.toOwnedSlice(self.gpa));
                    }
                } else {
                    try self.state.diagnostics.addMessage(.preprocess, "unclosed macro invocation", span);
                    return Error.Invalid;
                }
            }
        }

        if (arguments.items.len != macro.numArguments()) {
            const str = try std.fmt.allocPrint(self.state.arena, "wrong number of arguements passed to macro, expected {d}, found {d}", .{ macro.numArguments(), arguments.items.len });
            try self.state.diagnostics.addMessage(.preprocess, str, ident_span);
        }

        const output = try macro.expand(self.gpa, arguments.items);
        defer self.gpa.free(output);

        for (arguments.items) |arg| {
            self.gpa.free(arg);
        }

        try self.loadTokens(output);
    }

    fn handleError(self: *Preprocessor, arg: []const u8, directive_span: lib.Span) Error!void {
        try self.state.diagnostics.addMessage(.preprocess, arg, directive_span);
        return Error.Invalid;
    }

    fn peek(self: *Preprocessor) ?Token {
        if (self.stack.items.len == 0) {
            return null;
        }
        return self.stack.items[self.stack.items.len - 1];
    }

    // TODO: this is not a good imp
    fn parseQuoted(self: *Preprocessor, arg: []const u8, span: lib.Span) Error![]const u8 {
        var tokens = try lib.lex(arg, span.source, self.state);
        defer tokens.deinit(self.gpa);

        if (tokens.items.len != 1) {
            try self.state.diagnostics.addMessage(.preprocess, "expected single string literal", span);
            return Error.Invalid;
        }

        switch (tokens.items[0].tag) {
            .string => |s| return s,
            else => {
                try self.state.diagnostics.addMessage(.preprocess, "expected string literal", span);
                return Error.Invalid;
            },
        }
    }

    fn parseIdentifier(self: *Preprocessor, arg: []const u8, span: lib.Span) Error!lib.Identifier {
        var tokens = try lib.lex(arg, span.source, self.state);
        defer tokens.deinit(self.gpa);

        if (tokens.items.len != 1) {
            try self.state.diagnostics.addMessage(.preprocess, "expected single identifier", span);
            return Error.Invalid;
        }

        switch (tokens.items[0].tag) {
            .ident => |i| return i,
            else => {
                try self.state.diagnostics.addMessage(.preprocess, "expected identifier", span);
                return Error.Invalid;
            },
        }
    }

    fn assertEmptyArgs(self: *Preprocessor, args: []const u8, span: lib.Span) Error!void {
        if (args.len != 0) {
            try self.state.diagnostics.addMessage(.preprocess, "unexpected arguments", span);
            return Error.Invalid;
        }
    }

    fn parseMacro(self: *Preprocessor, args: []const u8, span: lib.Span) Error!Macro {
        var tokens_list = try lib.lex(args, span.source, self.state);
        defer tokens_list.deinit(self.gpa);

        var parser = lib.utils.TokenConsumer.new(tokens_list.items, &self.state.diagnostics, self.state.arena, .preprocess);
        var params = std.ArrayList(lib.Identifier).empty;
        defer params.deinit(self.gpa);

        const name = try parser.consumeIdent();

        const is_function_like = parser.consumeIfPresent(.open_paren);
        if (is_function_like) {
            if (!parser.consumeIfPresent(.close_paren)) {
                const first_ident = try parser.consumeIdent();
                try params.append(self.gpa, first_ident);

                while (parser.consumeIfPresent(.comma)) {
                    const ident = try parser.consumeIdent();
                    try params.append(self.gpa, ident);
                }

                try parser.consume(.close_paren);
            }
        }

        return try Macro.fromBody(self.gpa, name, &parser, params.items, is_function_like);
    }
};
