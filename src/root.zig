const std = @import("std");

pub const Constant = @import("constant.zig").Constant;
pub const Identifier = @import("Identifier.zig");
pub const Diagnostic = @import("Diagnostics.zig");
pub const diagnostics = @import("Diagnostics.zig");
pub const CompilerArgs = @import("args.zig");
pub const Diagnostics = Diagnostic.Store;
pub const File = @import("file.zig");
pub const FileId = File.FileId;
pub const Files = File.Store;
pub const Token = @import("lexer.zig").Token;
pub const CodeSource = preprocessor.CodeSource;
pub const Symbols = symbols.Symbols;
pub const Symbol = symbols.Symbol;
pub const Type = types.Type;

pub const lex = @import("lexer.zig").lex;
pub const parse = @import("parser.zig").parse;
pub const preprocessTokens = preprocessor.preprocessTokens;

pub const ast = @import("ast.zig");
pub const types = @import("types.zig");
pub const ansi = @import("ansi.zig");
pub const utils = @import("utils.zig");
pub const analysis = @import("analysis/mod.zig");
pub const preprocessor = @import("preprocessor/mod.zig");
pub const symbols = @import("symbols.zig");

pub const AllocError = std.mem.Allocator.Error;
pub const WriterError = std.Io.Writer.Error;

pub const State = struct {
    identifiers: Identifier.Interner,
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    files: Files,
    diagnostics: Diagnostics,

    pub fn init(gpa: std.mem.Allocator, arena: std.mem.Allocator) State {
        return .{
            .identifiers = Identifier.Interner.init(arena, gpa),
            .arena = arena,
            .gpa = gpa,
            .files = Files.init(gpa),
            .diagnostics = Diagnostics.init(arena, gpa),
        };
    }

    pub const LexError = error{ Invalid, OutOfMemory, FileNotFound };
    pub fn lex(self: *State, file_id: FileId) LexError!std.ArrayList(Token) {
        const file = self.files.get(file_id) orelse return LexError.FileNotFound;
        const source = file.source;
        const tokens = try @import("lexer.zig").lex(source, CodeSource.file(file_id), self);
        return tokens;
    }

    pub fn createFile(self: *State, text: []const u8, path: []const u8, name: []const u8) AllocError!FileId {
        const name_owned = try self.arena.dupe(u8, name);
        const path_owned = try self.arena.dupe(u8, path);
        const file_object = try self.files.newFile(path_owned, name_owned, text);
        try self.files.add(file_object);
        return file_object.id;
    }

    pub const OpenFileError = AllocError || std.Io.Reader.Error || std.Io.File.OpenError || std.Io.File.LengthError;
    pub fn openFile(self: *State, name: []const u8, io: std.Io) OpenFileError!FileId {
        const canonical_path = try std.fs.path.resolveAlloc(self.gpa, &.{name});
        defer self.gpa.free(canonical_path);

        if (self.files.path_to_id.get(canonical_path)) |id| {
            return id;
        }

        const cwd = std.Io.Dir.cwd();
        const file = try cwd.openFile(io, name, .{});
        const length = try file.length(io);
        var buf = try self.arena.alloc(u8, length);
        var file_reader = file.reader(io, buf);
        try file_reader.interface.readSliceAll(buf[0..]);

        return self.createFile(buf, canonical_path, name);
    }

    pub fn deinit(self: *State) void {
        self.diagnostics.deinit();
        self.identifiers.deinit();
        self.files.deinit();
    }
};

pub const Span = struct {
    source: CodeSource,
    start: u64,
    end: u64,

    pub fn new(start: u64, end: u64, source: CodeSource) Span {
        return .{ .start = start, .end = end, .source = source };
    }

    pub fn join(self: Span, other: Span) Span {
        if (!std.meta.eql(self.source, other.source)) {
            // i think this is better?
            return self;
        }
        return .{
            .source = self.source,
            .start = @min(self.start, other.start),
            .end = @max(self.end, other.end),
        };
    }
};
