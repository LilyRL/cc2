const app = @import("app.zig");
const std = @import("std");
const lib = @import("cc2");
const zgui = @import("zgui");

pub const FormattedToken = struct {
    color: u32,
    str: [:0]const u8,
    ptr: *lib.Token,
    newlines_before: usize,
    whitespace_before: f32,
};

pub fn formatTokenList(tokens: []lib.Token) []FormattedToken {
    const output = app.state.compiler_state.arena.alloc(FormattedToken, tokens.len) catch @panic("out of memory");

    var last_file: ?lib.FileId = null;
    var last_end: usize = 0;
    for (tokens, 0..) |*token, i| {
        const file_id = token.span.source.file_id;
        const file = app.state.files.list[file_id.raw];

        if (last_file == null or last_file.?.raw != file_id.raw) last_end = 0;
        last_file = file_id;

        var newlines_before: usize = 0;
        var whitespace_before: usize = 0;

        for (file.source[last_end..token.span.start]) |char| {
            switch (char) {
                '\n' => {
                    newlines_before += 1;
                    whitespace_before = 0;
                },
                '\r' => {},
                '\t' => whitespace_before += 4,
                else => whitespace_before += 1,
            }
        }

        last_end = token.span.end;

        output[i] = .{
            .color = tokenColor(token.*),
            .str = tokenString(token.*, &app.state.compiler_state) catch @panic("out of memory"),
            .newlines_before = newlines_before,
            .whitespace_before = @as(f32, @floatFromInt(whitespace_before)) * app.state.space_width,
            .ptr = token,
        };
    }

    return output;
}

pub fn renderTokenTab() void {
    if (renderTokenList(app.state.tokens.formatted, &app.state.tokens.selected, "Tokens")) {
        renderTokenInspector(app.state.tokens.selected);
    }
}

pub fn renderPreprocessedTab() void {
    if (renderTokenList(app.state.preprocessed.formatted, &app.state.preprocessed.selected, "Preprocessed")) {
        renderTokenInspector(app.state.preprocessed.selected);
    }
}

fn renderTokenList(list: []FormattedToken, selected: *?*lib.Token, name: [:0]const u8) bool {
    const visible = zgui.begin(name, .{});
    defer zgui.end();

    if (!visible) return false;

    zgui.pushStyleColor4f(.{ .idx = .button, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    zgui.pushStyleColor4f(.{ .idx = .button_hovered, .c = .{ 1.0, 1.0, 1.0, 0.1 } });
    zgui.pushStyleColor4f(.{ .idx = .button_active, .c = .{ 0.0, 0.0, 0.0, 0.0 } });
    defer zgui.popStyleColor(.{ .count = 3 });

    zgui.pushStyleVar2f(.{ .idx = .frame_padding, .v = .{ 0, 0 } });
    defer zgui.popStyleVar(.{});

    for (list, 0..) |token, i| {
        if (i != 0) {
            if (token.newlines_before == 0) {
                zgui.sameLine(.{ .spacing = token.whitespace_before });
            } else {
                for (0..token.newlines_before) |_| {
                    zgui.dummy(.{ .w = token.whitespace_before, .h = app.state.line_height });
                }
                zgui.sameLine(.{ .spacing = 0 });
            }
        }

        zgui.pushStyleColor1u(.{ .idx = .text, .c = token.color });
        defer zgui.popStyleColor(.{});

        zgui.pushIntId(@intCast(i + 18972));
        defer zgui.popId();

        if (zgui.button(token.str, .{})) {
            selected.* = token.ptr;
        }
    }

    return true;
}

fn renderTokenInspector(selected_token: ?*lib.Token) void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    if (selected_token) |token| {
        zgui.text("{s}", .{@tagName(token.tag)});

        switch (token.tag) {
            .ident => |i| zgui.text("value = {s}", .{app.state.compiler_state.identifiers.get(i).?}),
            .literal => |v| zgui.text("value = {}", .{v}),
            .string => |s| zgui.text("value = \"{s}\"", .{s}),
            .directive => |directive| zgui.text("name = \"{s}\"\nargs = [{s}]", .{ app.state.compiler_state.identifiers.get(directive.name).?, directive.arguements }),
            else => {},
        }

        const file = app.state.compiler_state.files.get(token.span.source.file_id).?;
        zgui.text("originated in {s}", .{file.path});
        if (token.span.source.is_generated)
            zgui.text("result of macro expansion", .{});
    } else {
        zgui.text("No token selected.", .{});
    }
}

fn tokenColor(token: lib.Token) u32 {
    return switch (token.tag) {
        .@"return", .@"if", .@"else", .goto, .do, .@"while", .@"for", .@"switch", .case, .default, .@"break", .@"continue", .static, .@"extern" => app.hl_keyword,
        .open_paren, .close_paren, .open_brace, .close_brace, .semicolon, .tilde, .hyphen, .add, .asterisk, .slash, .percent, .ampersand, .caret, .pipe, .lshift, .rshift, .bang, .ampersand_ampersand, .pipe_pipe, .equal_equal, .bang_equal, .less_than, .less_equal, .greater_than, .greater_equal, .question_mark, .colon, .comma, .equal, .add_equal, .sub_equal, .mul_equal, .div_equal, .rem_equal, .bit_and_equal, .bit_xor_equal, .bit_or_equal, .lshift_equal, .rshift_equal, .increment, .decrement => app.hl_operator,
        .int, .long, .void, .float, .double, .signed, .unsigned => app.hl_type,
        .literal, .inf_float, .inf_double, .nan_float, .nan_double => app.hl_literal,
        .string => app.hl_string,
        .directive => app.hl_directive,
        .ident => app.hl_ident,
    };
}

fn tokenString(self: lib.Token, compiler_state: *lib.State) lib.AllocError![:0]const u8 {
    if (!self.span.source.is_generated) {
        if (compiler_state.files.get(self.span.source.file_id)) |file| {
            const start: usize = @intCast(self.span.start);
            const end: usize = @intCast(self.span.end);

            if (start <= end and end <= file.source.len) {
                return compiler_state.arena.dupeSentinel(u8, file.source[start..end], 0);
            }
        }
    }

    return switch (self.tag) {
        .ident => |identifier| compiler_state.arena.dupeSentinel(u8, compiler_state.identifiers.get(identifier).?, 0),
        .literal => |constant| switch (constant) {
            .int => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .uint => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .long => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .ulong => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .float => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
            .double => |value| compiler_state.arena.printSentinel("{d}", .{value}, 0),
        },
        .directive => |directive| compiler_state.arena.printSentinel("#{s}{s}", .{
            compiler_state.identifiers.get(directive.name).?,
            directive.arguements,
        }, 0),
        .string => |string| compiler_state.arena.printSentinel("\"{s}\"", .{string}, 0),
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
