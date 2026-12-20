const lib = @import("root.zig");
const std = @import("std");
const Span = lib.Span;
const ansi = lib.ansi;

const Diagnostic = @This();

pub const Store = struct {
    diagnostics: std.ArrayList(Diagnostic),
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,

    pub fn init(arena: std.mem.Allocator, gpa: std.mem.Allocator) Store {
        return .{
            .diagnostics = std.ArrayList(Diagnostic).empty,
            .gpa = gpa,
            .arena = arena,
        };
    }

    pub fn add(self: *Store, diagnostic: Diagnostic) lib.AllocError!void {
        var d = diagnostic;
        d.labels = try self.arena.dupe(Label, diagnostic.labels);
        try self.diagnostics.append(self.gpa, d);
    }

    pub fn addMessage(self: *Store, stage: Stage, message: []const u8, span: Span) lib.AllocError!void {
        const diagnostic = Diagnostic{
            .stage = stage,
            .message = message,
            .labels = &.{},
            .span = span,
        };
        try self.add(diagnostic);
    }

    pub fn failWith(self: *Store, stage: Stage, message: []const u8, span: Span) error{ OutOfMemory, Invalid }!void {
        try self.addMessage(stage, message, span);
        return error.Invalid;
    }

    pub fn deinit(self: *Store) void {
        self.diagnostics.deinit(self.gpa);
    }

    pub fn isEmpty(self: *const Store) bool {
        return self.diagnostics.items.len == 0;
    }
};

stage: Stage,
span: Span,
message: []const u8,
labels: []const Label,

pub const Stage = enum { preprocess, lex, parse, resolve, analysis, typecheck, consteval, codegen, builtin };

pub const Label = struct {
    span: Span,
    message: []const u8,
};

fn lastCharOfLine(file: *const lib.File, line_index: usize) usize {
    if (line_index + 1 < file.linemap.items.len) {
        return file.linemap.items[line_index + 1] - 1;
    } else {
        return file.source.len - 1;
    }
}

fn firstCharOfLine(file: *const lib.File, line_index: usize) usize {
    if (file.linemap.items.len == 0) {
        return 0;
    } else {
        return file.linemap.items[line_index];
    }
}

fn printSpan(out: *std.Io.Writer, span: Span, file: ?lib.File, hl: []const u8) lib.WriterError!void {
    if (file) |f| {
        const start = @min(span.start, f.source.len);
        const end = start + @min(span.end -| start, f.source.len - start);

        const start_line = lib.utils.binarySearch(f.linemap.items, start);
        const end_line = @max(lib.utils.binarySearch(f.linemap.items, end), start_line);

        const start_line_first_char = firstCharOfLine(&f, start_line);
        const start_line_last_char = lastCharOfLine(&f, start_line);
        const end_line_first_char = firstCharOfLine(&f, end_line);
        const end_line_last_char = lastCharOfLine(&f, end_line);

        try out.print("    --> {s}{s}:{d}:{d}{s}\n", .{ ansi.fg.high_intensity.white, f.path, start_line + 1, start - start_line_first_char, ansi.reset });
        try out.print("{d: >4} |  {s}{s}{s}", .{ start_line + 1, f.source[start_line_first_char..start], hl, f.source[start..@max(start, @min(start_line_last_char, end))] });

        if (end_line > start_line + 1) {
            for (start_line + 1..end_line) |i| {
                const line_first_char = f.linemap.items[i];
                const line_last_char = lastCharOfLine(&f, i);
                try out.print("{s}{d: >4} |  {s}{s}\n", .{ ansi.reset, i + 1, hl, f.source[line_first_char..line_last_char] });
            }
        }

        const tail_start = @min(end, end_line_last_char);

        if (end_line != start_line) {
            try out.print("{s}{d: >4} |  {s}{s}{s}{s}", .{ ansi.reset, end_line, hl, f.source[end_line_first_char..end], ansi.reset, f.source[tail_start..end_line_last_char] });
        } else {
            try out.print("{s}{s}", .{ ansi.reset, f.source[tail_start..end_line_last_char] });
        }
    } else {
        try out.writeAll("Could not load source for this file");
    }
}

pub fn print(self: *const Diagnostic, state: *const lib.State, out: *std.Io.Writer) lib.WriterError!void {
    try out.writeAll(ansi.fg.bold.red);

    try out.writeAll(switch (self.stage) {
        .preprocess => "error(preprocessing): ",
        .lex => "error(lexing): ",
        .parse => "error(parsing): ",
        .resolve => "error(resolving): ",
        .typecheck => "error(typechecking): ",
        .analysis => "error(analysis): ",
        .consteval => "error(const evaluation): ",
        .codegen => "error(code generation): ",
        .builtin => "error(builtin expansion): ",
    });

    try out.writeAll(ansi.fg.high_intensity.white);
    try out.writeAll(self.message);
    try out.writeAll("\n");
    try out.writeAll(ansi.reset);

    const file = state.files.get(self.span.source.file_id);
    try printSpan(out, self.span, file, ansi.fg.underline.red);

    for (self.labels) |label| {
        try out.writeAll("\n\n");
        try out.print("{s}note{s}: {s}{s}{s}\n", .{ ansi.fg.blue, ansi.reset, ansi.fg.high_intensity.white, label.message, ansi.reset });
        try printSpan(out, label.span, file, ansi.fg.underline.blue);
    }

    try out.writeAll("\n\n");
}
