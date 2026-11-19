const std = @import("std");
const lib = @import("../root.zig");

pub const expr = @import("expr.zig");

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

    pub fn dummy() CodeSource {
        return .{
            .file_id = .{ .raw = std.math.maxInt(usize) },
            .is_generated = true,
        };
    }
};

pub fn preprocessTokens(tokens: []const Token, state: *lib.State, io: std.Io) Error!std.ArrayList(Token) {
    var preprocessor = try Preprocessor.new(state, io);
    defer preprocessor.deinit();
    errdefer preprocessor.out.deinit(state.gpa);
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

const directive_map = std.StaticStringMap(Directive).initComptime(.{
    .{ "include", .include },
    .{ "define", .define },
    .{ "undef", .undef },
    .{ "if", .@"if" },
    .{ "elif", .elif },
    .{ "else", .@"else" },
    .{ "endif", .endif },
    .{ "ifdef", .ifdef },
    .{ "ifndef", .ifndef },
    .{ "error", .@"error" },
    .{ "pragma", .pragma },
    .{ "", .null },
});

pub const Macro = struct {
    const FormatSegment = union(enum) {
        tokens: []Token,
        argument: usize,
    };

    name: lib.Identifier,
    // we must distinguish between F and F()
    is_function_like: bool,
    format: []FormatSegment,
    num_arguments: usize,

    fn expand(self: *const Macro, alloc: std.mem.Allocator, arguments: []const []const Token) lib.AllocError![]Token {
        std.debug.assert(arguments.len == self.num_arguments);

        var size: usize = 0;
        for (self.format) |segment| {
            size += switch (segment) {
                .tokens => |tokens| tokens.len,
                .argument => |index| arguments[index].len,
            };
        }

        const out = try alloc.alloc(Token, size);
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

    fn argumentIndex(param_names: []const lib.Identifier, ident: lib.Identifier) ?usize {
        for (param_names, 0..) |param, i| {
            if (param.id == ident.id) return i;
        }
        return null;
    }

    fn fromBody(alloc: std.mem.Allocator, name: lib.Identifier, parser: *lib.utils.TokenConsumer, param_names: []const lib.Identifier, is_function_like: bool) !Macro {
        var format = std.ArrayList(FormatSegment).empty;
        var start = parser.i;

        while (parser.next()) |token| {
            const ident = switch (token.tag) {
                .ident => |i| i,
                else => continue,
            };

            const arg_index = argumentIndex(param_names, ident) orelse continue;

            if (parser.i - 1 > start) {
                const tokens = try alloc.dupe(Token, parser.tokens[start .. parser.i - 1]);
                try format.append(alloc, .{ .tokens = tokens });
            }

            try format.append(alloc, .{ .argument = arg_index });
            start = parser.i;
        }

        if (parser.tokens.len > start) {
            const tokens = try alloc.dupe(Token, parser.tokens[start..]);
            try format.append(alloc, .{ .tokens = tokens });
        }

        return .{
            .name = name,
            .format = try format.toOwnedSlice(alloc),
            .num_arguments = param_names.len,
            .is_function_like = is_function_like,
        };
    }

    fn deinit(self: *const Macro, alloc: std.mem.Allocator) void {
        for (self.format) |segment| {
            switch (segment) {
                .tokens => |tokens| alloc.free(tokens),
                .argument => {},
            }
        }

        alloc.free(self.format);
    }
};

const CondFrame = struct { active: bool, branch_taken: bool, saw_else: bool };

// macro is active until stack length == base
const ExpansionFrame = struct { name: lib.Identifier, base: usize };

const Preprocessor = struct {
    state: *lib.State,
    io: std.Io,

    stack: std.ArrayList(Token),
    cond_stack: std.ArrayList(CondFrame),
    out: std.ArrayList(Token),
    macros: std.AutoHashMap(lib.Identifier, Macro),
    // stores currently expanding macros, and disables them until they've finished expanding,
    // so that you can't have infinite recursion
    // https://en.wikipedia.org/wiki/Painted_blue
    expansion_stack: std.ArrayList(ExpansionFrame),
    include_stack: std.ArrayList(usize),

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
            .expansion_stack = std.ArrayList(ExpansionFrame).empty,
            .include_stack = std.ArrayList(usize).empty,
            .included_files = std.AutoHashMap(lib.FileId, void).init(state.gpa),
            .max_include_depth = 64,
            .gpa = state.gpa,
        };
    }

    fn lookupDirective(self: *const Preprocessor, name: lib.Identifier) ?Directive {
        return directive_map.get(self.state.identifiers.get(name) orelse "");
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
        self.cond_stack.deinit(self.gpa);
        self.expansion_stack.deinit(self.gpa);
        self.include_stack.deinit(self.gpa);
        self.macros.deinit();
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
                            if (self.isExpansionDisabled(i)) {
                                try self.out.append(self.gpa, token);
                            } else {
                                try self.handleMacro(macro, token.span);
                            }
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

            self.finishFinishedExpansions();
        }
    }

    fn isExpansionDisabled(self: *const Preprocessor, name: lib.Identifier) bool {
        for (self.expansion_stack.items) |frame| {
            if (frame.name.id == name.id) {
                return true;
            }
        }
        return false;
    }

    const ExpansionMode = enum { tokens, condition };

    fn expandTokenList(
        self: *Preprocessor,
        input: []const Token,
        out: *std.ArrayList(Token),
        disabled: *std.AutoHashMap(lib.Identifier, void),
        mode: ExpansionMode,
    ) Error!void {
        var i: usize = 0;

        while (i < input.len) {
            const token = input[i];

            if (token.tag == .ident) {
                const id = token.tag.ident;

                if (mode == .condition and id.id == (try self.state.identifiers.intern("defined")).id) {
                    const name, const span = try self.consumeDefined(input, &i);
                    const value: i64 = if (self.macros.contains(name)) 1 else 0;

                    try out.append(self.gpa, .{
                        .span = span,
                        .tag = .{ .literal = .{ .long = value } },
                    });
                    continue;
                }

                if (self.macros.get(id)) |macro| {
                    if (!disabled.contains(id)) {
                        try self.expandMacro(macro, input, &i, out, disabled, mode);
                        continue;
                    }
                }

                if (mode == .condition) {
                    try out.append(self.gpa, .{ .tag = .{ .literal = .{ .int = 0 } }, .span = token.span });
                    i += 1;
                    continue;
                }
            }

            try out.append(self.gpa, token);
            i += 1;
        }
    }

    fn expandMacro(
        self: *Preprocessor,
        macro: Macro,
        input: []const Token,
        i: *usize,
        out: *std.ArrayList(Token),
        disabled: *std.AutoHashMap(lib.Identifier, void),
        mode: ExpansionMode,
    ) Error!void {
        var arguments = std.ArrayList([]const Token).empty;
        defer {
            for (arguments.items) |arg| {
                if (arg.len != 0) self.gpa.free(arg);
            }
            arguments.deinit(self.gpa);
        }

        var next = i.* + 1;

        if (macro.is_function_like) {
            if (next >= input.len or input[next].tag != .open_paren) {
                if (mode == .condition) {
                    try out.append(self.gpa, .{ .tag = .{ .literal = .{ .int = 0 } }, .span = input[i.*].span });
                } else {
                    try out.append(self.gpa, input[i.*]);
                }
                i.* = next;
                return;
            }

            try self.parseMacroArgumentsFromSlice(macro, input, &next, &arguments);
        }

        try self.ensureArgumentCount(macro, arguments.items.len, input[i.*].span);

        var expanded_arguments = try self.expandArguments(arguments.items, disabled, mode);
        defer expanded_arguments.deinit();

        const replacement = try macro.expand(self.gpa, expanded_arguments.list.items);
        defer self.gpa.free(replacement);

        try disabled.put(macro.name, {});
        defer _ = disabled.remove(macro.name);

        try self.expandTokenList(replacement, out, disabled, mode);

        i.* = next;
    }

    fn ensureArgumentCount(self: *Preprocessor, macro: Macro, found: usize, span: lib.Span) Error!void {
        if (found == macro.num_arguments) return;

        const str = try std.fmt.allocPrint(
            self.state.arena,
            "wrong number of arguments passed to macro, expected {d}, found {d}",
            .{ macro.num_arguments, found },
        );
        try self.state.diagnostics.addMessage(.preprocess, str, span);
        return Error.Invalid;
    }

    const ExpandedArguments = struct {
        list: std.ArrayList([]const Token),
        gpa: std.mem.Allocator,

        fn deinit(self: *ExpandedArguments) void {
            for (self.list.items) |arg| {
                if (arg.len != 0) self.gpa.free(arg);
            }
            self.list.deinit(self.gpa);
        }
    };

    fn expandArguments(
        self: *Preprocessor,
        arguments: []const []const Token,
        disabled: *std.AutoHashMap(lib.Identifier, void),
        mode: ExpansionMode,
    ) Error!ExpandedArguments {
        var expanded_arguments = ExpandedArguments{
            .list = std.ArrayList([]const Token).empty,
            .gpa = self.gpa,
        };
        errdefer expanded_arguments.deinit();

        for (arguments) |arg| {
            var expanded = std.ArrayList(Token).empty;
            defer expanded.deinit(self.gpa);
            try self.expandTokenList(arg, &expanded, disabled, mode);

            if (expanded.items.len == 0) {
                try expanded_arguments.list.append(self.gpa, &.{});
            } else {
                try expanded_arguments.list.append(self.gpa, try expanded.toOwnedSlice(self.gpa));
            }
        }

        return expanded_arguments;
    }

    fn finishFinishedExpansions(self: *Preprocessor) void {
        while (self.expansion_stack.items.len != 0) {
            const frame = self.expansion_stack.items[self.expansion_stack.items.len - 1];
            if (self.stack.items.len > frame.base) {
                break;
            }
            _ = self.expansion_stack.pop();
        }

        while (self.include_stack.items.len != 0) {
            const base = self.include_stack.items[self.include_stack.items.len - 1];
            if (self.stack.items.len > base) {
                break;
            }
            _ = self.include_stack.pop();
        }
    }

    fn evaluateCondition(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!bool {
        var tokens = try lib.lexer.lex(args, directive_span.source, self.state);
        defer tokens.deinit(self.gpa);

        var expanded = std.ArrayList(Token).empty;
        defer expanded.deinit(self.gpa);

        var disabled = std.AutoHashMap(lib.Identifier, void).init(self.gpa);
        defer disabled.deinit();
        try self.expandTokenList(tokens.items, &expanded, &disabled, .condition);

        var parser = expr.Parser.init(expanded.items, self.state, directive_span);
        const parsed = try parser.parse();
        const value = try expr.evaluate(parsed, &self.state.diagnostics);
        return value.truthy();
    }

    fn parseMacroArgumentsFromSlice(
        self: *Preprocessor,
        macro: Macro,
        input: []const Token,
        i: *usize,
        arguments: *std.ArrayList([]const Token),
    ) Error!void {
        std.debug.assert(input[i.*].tag == .open_paren);
        i.* += 1;

        var argument_buffer = std.ArrayList(Token).empty;
        defer argument_buffer.deinit(self.gpa);

        var depth: usize = 1;

        while (i.* < input.len) {
            const token = input[i.*];
            i.* += 1;

            if (try self.consumeArgumentToken(token, &depth, &argument_buffer, arguments, macro.num_arguments)) {
                return;
            }
        }

        try self.state.diagnostics.addMessage(.preprocess, "unclosed macro invocation", input[i.* - 1].span);
        return Error.Invalid;
    }

    fn consumeArgumentToken(
        self: *Preprocessor,
        token: Token,
        depth: *usize,
        buffer: *std.ArrayList(Token),
        arguments: *std.ArrayList([]const Token),
        num_arguments: usize,
    ) Error!bool {
        switch (token.tag) {
            .open_paren => {
                depth.* += 1;
                try buffer.append(self.gpa, token);
            },
            .close_paren => {
                depth.* -= 1;
                if (depth.* == 0) {
                    if (!(buffer.items.len == 0 and arguments.items.len == 0 and num_arguments == 0)) {
                        try self.appendArgument(arguments, buffer);
                    }
                    return true;
                }
                try buffer.append(self.gpa, token);
            },
            .comma => {
                if (depth.* == 1) {
                    try self.appendArgument(arguments, buffer);
                } else {
                    try buffer.append(self.gpa, token);
                }
            },
            else => try buffer.append(self.gpa, token),
        }

        return false;
    }

    fn appendArgument(
        self: *Preprocessor,
        arguments: *std.ArrayList([]const Token),
        buffer: *std.ArrayList(Token),
    ) Error!void {
        if (buffer.items.len == 0) {
            try arguments.append(self.gpa, &.{});
        } else {
            try arguments.append(self.gpa, try buffer.toOwnedSlice(self.gpa));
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
        return if (self.cond_stack.last()) |top| top.active else true;
    }

    fn isParentActive(self: *const Preprocessor) bool {
        const items = self.cond_stack.items;
        return items.len < 2 or items[items.len - 2].active;
    }

    fn pushConditional(self: *Preprocessor, active: bool) Error!void {
        try self.cond_stack.append(self.gpa, .{
            .active = active,
            .branch_taken = active,
            .saw_else = false,
        });
    }

    fn handleDirective(self: *Preprocessor, name: lib.Identifier, args: []const u8, span: lib.Span) Error!void {
        const directive = self.lookupDirective(name) orelse {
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

        if (self.macros.fetchRemove(macro.name)) |old| old.value.deinit(self.gpa);

        try self.macros.put(macro.name, macro);
    }

    fn handleUndef(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        const ident = try self.parseIdentifier(args, directive_span);

        if (self.macros.fetchRemove(ident)) |old| old.value.deinit(self.gpa);
    }

    fn handleIf(self: *Preprocessor, args: []const u8, directive_span: lib.Span) Error!void {
        const parent_active = self.isActive();
        const condition_met = if (parent_active)
            try self.evaluateCondition(args, directive_span)
        else
            false;

        try self.pushConditional(parent_active and condition_met);
    }

    fn handleIfDef(self: *Preprocessor, args: []const u8, directive_span: lib.Span, invert: bool) Error!void {
        const parent_active = self.isActive();
        const ident = try self.parseIdentifier(args, directive_span);
        const condition_met = self.macros.contains(ident) != invert;

        try self.pushConditional(parent_active and condition_met);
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

        const parent_active = self.isParentActive();
        const condition_met = if (parent_active)
            try self.evaluateCondition(args, directive_span)
        else
            false;

        frame.active = parent_active and condition_met and !frame.branch_taken;
        frame.branch_taken = frame.branch_taken or frame.active;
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
        frame.branch_taken = true;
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

        var resolved_path = path;
        if (!std.fs.path.isAbsolute(path)) {
            if (self.state.files.get(directive_span.source.file_id)) |current_file| {
                const dir = std.fs.path.dirname(current_file.path) orelse ".";
                resolved_path = try std.fs.path.join(self.state.arena, &.{ dir, path });
            }
        }

        const file = try self.state.openFile(resolved_path);
        var tokens = try self.state.lex(file);
        defer tokens.deinit(self.gpa);

        if (try self.fileHasPragmaOnce(tokens.items) and self.included_files.contains(file)) {
            return;
        }

        if (self.include_stack.items.len >= self.max_include_depth) {
            try self.state.diagnostics.addMessage(.preprocess, "maximum include depth exceeded", directive_span);
            return Error.Invalid;
        }

        try self.included_files.put(file, {});
        try self.include_stack.append(self.gpa, self.stack.items.len);
        try self.loadTokens(tokens.items);
    }

    fn fileHasPragmaOnce(self: *Preprocessor, tokens: []const Token) Error!bool {
        for (tokens) |token| {
            const directive = switch (token.tag) {
                .directive => |d| d,
                else => continue,
            };

            if (self.lookupDirective(directive.name) != .pragma) continue;

            if (std.mem.eql(u8, std.mem.trim(u8, directive.arguements, " \t\r\n"), "once")) {
                return true;
            }
        }

        return false;
    }

    fn handleMacro(self: *Preprocessor, macro: Macro, ident_span: lib.Span) Error!void {
        var span = ident_span;
        var arguments = std.ArrayList([]const Token).empty;
        defer {
            for (arguments.items) |arg| {
                if (arg.len != 0) self.gpa.free(arg);
            }
            arguments.deinit(self.gpa);
        }

        if (macro.is_function_like) {
            const peeked = self.peek() orelse {
                try self.out.append(self.gpa, .{ .span = ident_span, .tag = .{ .ident = macro.name } });
                return;
            };

            if (peeked.tag != .open_paren) {
                try self.out.append(self.gpa, .{ .span = ident_span, .tag = .{ .ident = macro.name } });
                return;
            }

            _ = self.stack.pop();

            var argument_buffer = std.ArrayList(Token).empty;
            defer argument_buffer.deinit(self.gpa);

            var depth: usize = 1;
            var closed = false;

            while (self.stack.pop()) |token| {
                span.end = token.span.end;
                if (try self.consumeArgumentToken(token, &depth, &argument_buffer, &arguments, macro.num_arguments)) {
                    closed = true;
                    break;
                }
            }

            if (!closed) {
                try self.state.diagnostics.addMessage(.preprocess, "unclosed macro invocation", span);
                return Error.Invalid;
            }
        }

        try self.ensureArgumentCount(macro, arguments.items.len, ident_span);

        var disabled = std.AutoHashMap(lib.Identifier, void).init(self.gpa);
        defer disabled.deinit();

        for (self.expansion_stack.items) |frame| {
            try disabled.put(frame.name, {});
        }

        var expanded_arguments = try self.expandArguments(arguments.items, &disabled, .tokens);
        defer expanded_arguments.deinit();

        const output = try macro.expand(self.gpa, expanded_arguments.list.items);
        defer self.gpa.free(output);

        if (output.len != 0) {
            try self.expansion_stack.append(self.gpa, .{ .name = macro.name, .base = self.stack.items.len });
            try self.loadTokens(output);
        }
    }

    fn handleError(self: *Preprocessor, arg: []const u8, directive_span: lib.Span) Error!void {
        const message = std.mem.trim(u8, arg, " \t\r\n");
        try self.state.diagnostics.addMessage(.preprocess, message, directive_span);
        return Error.Invalid;
    }

    fn peek(self: *Preprocessor) ?Token {
        return self.stack.last();
    }

    fn lexSingle(self: *Preprocessor, arg: []const u8, span: lib.Span, description: []const u8) Error!Token {
        var tokens = try lib.lexer.lex(arg, span.source, self.state);
        defer tokens.deinit(self.gpa);

        if (tokens.items.len != 1) {
            const message = try std.fmt.allocPrint(self.state.arena, "expected single {s}", .{description});
            try self.state.diagnostics.addMessage(.preprocess, message, span);
            return Error.Invalid;
        }

        return tokens.items[0];
    }

    fn parseQuoted(self: *Preprocessor, arg: []const u8, span: lib.Span) Error![]const u8 {
        const token = try self.lexSingle(arg, span, "string literal");
        return switch (token.tag) {
            .string => |s| s,
            else => {
                try self.state.diagnostics.addMessage(.preprocess, "expected string literal", span);
                return Error.Invalid;
            },
        };
    }

    fn parseIdentifier(self: *Preprocessor, arg: []const u8, span: lib.Span) Error!lib.Identifier {
        const token = try self.lexSingle(arg, span, "identifier");
        return switch (token.tag) {
            .ident => |i| i,
            else => {
                try self.state.diagnostics.addMessage(.preprocess, "expected identifier", span);
                return Error.Invalid;
            },
        };
    }

    fn assertEmptyArgs(self: *Preprocessor, args: []const u8, span: lib.Span) Error!void {
        if (std.mem.trim(u8, args, " \t\r\n").len != 0) {
            try self.state.diagnostics.addMessage(.preprocess, "unexpected arguments", span);
            return Error.Invalid;
        }
    }

    fn parseMacro(self: *Preprocessor, args: []const u8, span: lib.Span) Error!Macro {
        var tokens_list = try lib.lexer.lex(args, span.source, self.state);
        defer tokens_list.deinit(self.gpa);

        if (tokens_list.items.len == 0) {
            try self.state.diagnostics.addMessage(.preprocess, "expected macro name", span);
            return Error.Invalid;
        }

        var parser = lib.utils.TokenConsumer.new(tokens_list.items, &self.state.diagnostics, self.state.arena, .preprocess);
        var params = std.ArrayList(lib.Identifier).empty;
        defer params.deinit(self.gpa);

        const name = try parser.consumeIdent();

        // significant whitespace WOOHOO
        // F(x) != F (x)
        var is_function_like = false;
        if (parser.peek()) |open_paren| {
            if (open_paren.tag == .open_paren and open_paren.span.start == parser.prev().span.end) {
                _ = parser.next();
                is_function_like = true;

                if (!parser.consumeIfPresent(.close_paren)) {
                    while (true) {
                        try params.append(self.gpa, try parser.consumeIdent());
                        if (!parser.consumeIfPresent(.comma)) break;
                    }

                    try parser.consume(.close_paren);
                }
            }
        }

        return try Macro.fromBody(self.gpa, name, &parser, params.items, is_function_like);
    }
};
