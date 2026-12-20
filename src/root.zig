const std = @import("std");

pub const CompilerArgs = @import("Args.zig");
pub const Constant = @import("constant.zig").Constant;
pub const Diagnostic = @import("Diagnostics.zig");
pub const diagnostics = @import("Diagnostics.zig");
pub const Diagnostics = Diagnostic.Store;
pub const File = @import("File.zig");
pub const FileId = File.FileId;
pub const Files = File.Store;
pub const Identifier = @import("Identifier.zig");
pub const Token = @import("lexer.zig").Token;
pub const CodeSource = preprocessor.CodeSource;
pub const Symbols = symbols.Symbols;
pub const Symbol = symbols.Symbol;
pub const Type = types.Type;
pub const Target = @import("Target.zig");

pub const analysis = @import("analysis/mod.zig");
pub const ansi = @import("ansi.zig");
pub const assembly = @import("asm/mod.zig");
pub const ast = @import("ast.zig");
pub const builtins = @import("builtins.zig");
pub const harness = @import("harness.zig");
pub const lexer = @import("lexer.zig");
pub const parser = @import("parser.zig");
pub const preprocessor = @import("preprocessor/mod.zig");
pub const symbols = @import("symbols.zig");
pub const tacky = @import("tacky/mod.zig");
pub const types = @import("types.zig");
pub const utils = @import("utils.zig");

pub const AllocError = std.mem.Allocator.Error;
pub const WriterError = std.Io.Writer.Error;
const WriteAsmError = std.Io.Dir.CreateDirPathError || std.Io.File.OpenError || WriterError || std.Io.File.Writer.Error;
pub const Builtin = builtins.Builtin;

pub const State = struct {
    identifiers: Identifier.Interner,
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    files: Files,
    diagnostics: Diagnostics,
    symbols: Symbols,
    io: std.Io,
    target: Target,

    pub fn init(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, args: CompilerArgs) State {
        return .{
            .identifiers = Identifier.Interner.init(arena, gpa),
            .arena = arena,
            .gpa = gpa,
            .files = Files.init(gpa),
            .diagnostics = Diagnostics.init(arena, gpa),
            .io = io,
            .symbols = Symbols.init(gpa),
            .target = Target{
                .accurate_float_conversions = !args.fast_float_conversions,
                .binary_format = args.binary_format,
                .use_avx = args.use_avx,
                .word_size = args.word_size,
            },
        };
    }

    pub const LexError = error{ Invalid, OutOfMemory, FileNotFound };
    pub fn lex(self: *State, file_id: FileId) LexError!std.ArrayList(Token) {
        const file = self.files.get(file_id) orelse return LexError.FileNotFound;
        const source = file.source;
        const tokens = try @import("lexer.zig").lex(source, CodeSource.file(file_id), self);
        return tokens;
    }

    pub fn preprocessTokens(self: *State, tokens: []const Token) preprocessor.Error!std.ArrayList(Token) {
        return preprocessor.preprocessTokens(tokens, self, self.io);
    }

    pub fn parse(self: *State, tokens: []const Token) parser.Error!ast.Program {
        return parser.parse(tokens, self);
    }

    pub fn runAnalysis(self: *State, program: *ast.Program) analysis.Error!void {
        try analysis.runAnalysis(program, self);
    }

    pub fn lowerAst(self: *State, program: *const ast.Program) tacky.Error!tacky.Program {
        return tacky.lowerProgram(program, self);
    }

    pub fn applyTackyTransformations(self: *State, program: *tacky.Program) tacky.transformations.Error!void {
        return tacky.transformations.applyTransformations(program, self);
    }

    pub fn lowerTacky(self: *State, program: *const tacky.Program) assembly.Error!assembly.Program {
        return assembly.lowerProgram(program, self);
    }

    pub fn asmFixups(self: *State, program: *assembly.Program) assembly.Error!void {
        try assembly.fixups.applyFixups(program, self);
    }

    pub fn writeAsmToFile(self: *State, program: *assembly.Program, name: []const u8) WriteAsmError!void {
        const cwd = std.Io.Dir.cwd();
        if (std.Io.Dir.path.dirname(name)) |dir| {
            if (dir.len != 0) try cwd.createDirPath(self.io, dir);
        }

        const file = try cwd.createFile(self.io, name, .{});
        defer file.close(self.io);

        var buf: [4096]u8 = undefined;
        var writer = file.writer(self.io, &buf);
        try assembly.emission.writeProgram(program, &writer.interface, self);
        try writer.flush();
    }

    pub fn createFile(self: *State, text: []const u8, path: []const u8, name: []const u8) AllocError!FileId {
        const name_owned = try self.arena.dupe(u8, name);
        const path_owned = try self.arena.dupe(u8, path);
        const file_object = try self.files.newFile(path_owned, name_owned, text);
        return file_object.id;
    }

    pub const OpenFileError = AllocError || std.Io.Reader.Error || std.Io.File.OpenError || std.Io.File.LengthError;
    pub fn openFile(self: *State, name: []const u8) OpenFileError!FileId {
        const canonical_path = try std.Io.Dir.path.resolveAlloc(self.gpa, &.{name});
        defer self.gpa.free(canonical_path);

        if (self.files.path_to_id.get(canonical_path)) |id| {
            return id;
        }

        const cwd = std.Io.Dir.cwd();
        const file = try cwd.openFile(self.io, name, .{});
        defer file.close(self.io);
        const length = try file.length(self.io);
        var buf = try self.arena.alloc(u8, length);
        var file_reader = file.reader(self.io, buf);
        try file_reader.interface.readSliceAll(buf[0..]);

        return self.createFile(buf, canonical_path, name);
    }

    pub fn deinit(self: *State) void {
        self.diagnostics.deinit();
        self.identifiers.deinit();
        self.files.deinit();
        self.symbols.deinit();
    }
};

pub const Span = struct {
    source: CodeSource,
    start: u64,
    end: u64,

    pub fn new(start: u64, end: u64, source: CodeSource) Span {
        return .{ .start = start, .end = end, .source = source };
    }

    pub fn dummy() Span {
        return .new(0, 0, .dummy());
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
