const lib = @import("root.zig");
const std = @import("std");

pub const Error = error{ InvalidArgs, OutOfMemory, HelpRequested } || lib.WriterError;

const Self = @This();

input_path: []const u8 = "",
output_path: []const u8 = "",
assembly_path: []const u8 = "output/asm.s",
ir_path: []const u8 = "output/tacky",
ir_extra_path: []const u8 = "output/tacky_extra",
ast_path: []const u8 = "output/ast",
tokens_path: []const u8 = "output/tokens",

lex_only: bool = false,
parse_only: bool = false,
validate_only: bool = false,
tacky_only: bool = false,
codegen_only: bool = false,
dont_assemble: bool = false,
keep_intermediates: bool = false,

no_bounds_checks: bool = false,
wrap_overflow: bool = false,
no_float_checks: bool = false,
fast_float_conversions: bool = false,

generate_object: bool = false,
binary_format: lib.Target.BinaryFormat = .elf,
word_size: usize = 64,
use_avx: bool = false,
// includes the -l prefix, because all we do with this is spit it back out into gcc with that prefix anyway
linked: std.ArrayList([]const u8) = std.ArrayList([]const u8).empty,

pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
    self.linked.deinit(gpa);
}

const NamedArg = enum {
    help,
    output_path,
    lex_only,
    parse_only,
    validate_only,
    tacky_only,
    codegen_only,
    dont_assemble,
    keep_intermediates,
    generate_object,
    no_bounds_checks,
    wrap_overflow,
    no_float_checks,
    fast_float_conversions,
    binary_format_elf,
    binary_format_mach,
    word_size_32,
    word_size_64,
    use_avx,
};

const table = [_]struct { []const u8, NamedArg }{
    .{ "--help", .help },
    .{ "-h", .help },
    .{ "--output", .output_path },
    .{ "--lex", .lex_only },
    .{ "--parse", .parse_only },
    .{ "--validate", .validate_only },
    .{ "--tacky", .tacky_only },
    .{ "--codegen", .codegen_only },
    .{ "-S", .dont_assemble },
    .{ "--keep-intermediates", .keep_intermediates },
    .{ "-o", .output_path },
    .{ "--object", .generate_object },
    .{ "-c", .generate_object },
    .{ "--no-bounds-checks", .no_bounds_checks },
    .{ "--wrap-overflow", .wrap_overflow },
    .{ "--no-float-checks", .no_float_checks },
    .{ "--fast-float-conversions", .fast_float_conversions },
    .{ "--binary-format=elf", .binary_format_elf },
    .{ "--binary-format=mach", .binary_format_mach },
    .{ "--word-size=32", .word_size_32 },
    .{ "--word-size=64", .word_size_64 },
    .{ "--use-avx", .use_avx },
};

fn printHelp(writer: anytype) lib.WriterError!void {
    try writer.writeAll("Usage: cc2 [options] <input file>\n");
    try writer.writeAll("Options:\n");
    try writer.writeAll("  --help, -h                     Show this help message\n");
    try writer.writeAll("  --output <file>                Specify output file path\n");
    try writer.writeAll("  --lex                          Only lex the input file\n");
    try writer.writeAll("  --parse                        Only parse the input file\n");
    try writer.writeAll("  --validate                     Only validate the input file\n");
    try writer.writeAll("  --tacky                        Only generate IR for the input file\n");
    try writer.writeAll("  --codegen                      Only generate code for the input file\n");
    try writer.writeAll("  -S                             Do not assemble the generated code\n");
    try writer.writeAll("  --keep-intermediates           Keep the generated assembly file\n");
    try writer.writeAll("  -o <file>                      Specify output file path\n");
    try writer.writeAll("  -c, --object                   Generate object file instead of executable\n");
    try writer.writeAll("  -l                             Link a library (e.g. -lm)\n");
    try writer.writeAll("  --no-bounds-checks             Disable bounds checks\n");
    try writer.writeAll("  --wrap-overflow                Enable wrap-around on integer overflow\n");
    try writer.writeAll("  --no-float-checks              Disable floating-point checks\n");
    try writer.writeAll("  --fast-float-conversions       Use faster, less accurate floating-point conversions\n");
    try writer.writeAll("  --binary-format=elf            Emit an ELF binary\n");
    try writer.writeAll("  --binary-format=mach           Emit a Mach-O binary\n");
    try writer.writeAll("  --word-size=32                 Target a 32-bit platform\n");
    try writer.writeAll("  --word-size=64                 Target a 64-bit platform\n");
    try writer.writeAll("  --use-avx                      Use AVX instructions for floating-point operations\n");
}

pub fn parse(in: std.process.Args, gpa: std.mem.Allocator, arena: std.mem.Allocator, stdout: *std.Io.Writer, stderr: *std.Io.Writer) Error!Self {
    var args = Self{};
    var has_input_path = false;

    var iter = try in.iterateAllocator(gpa);
    defer iter.deinit();

    _ = iter.skip(); // skip program name

    while (iter.next()) |arg| {
        var action: ?NamedArg = null;
        inline for (table) |entry| {
            if (std.mem.eql(u8, arg, entry[0])) action = entry[1];
        }

        if (action == null) {
            if (arg[0] == '-') {
                if (arg[1] == 'l') {
                    if (arg.len == 2) {
                        try stderr.writeAll("-l requires an arguement");
                        return Error.InvalidArgs;
                    }

                    try args.linked.append(gpa, arg);
                } else {
                    stderr.print("cc2: unrecognized argument '{s}'\n", .{arg}) catch {};
                    try Self.printHelp(stderr);
                    return error.InvalidArgs;
                }
            } else {
                args.input_path = arg;
                has_input_path = true;
            }
            continue;
        }

        switch (action.?) {
            .output_path => args.output_path = iter.next() orelse return error.InvalidArgs,
            .lex_only => args.lex_only = true,
            .parse_only => args.parse_only = true,
            .validate_only => args.validate_only = true,
            .tacky_only => args.tacky_only = true,
            .codegen_only => args.codegen_only = true,
            .dont_assemble => args.dont_assemble = true,
            .keep_intermediates => args.keep_intermediates = true,
            .generate_object => args.generate_object = true,
            .no_bounds_checks => args.no_bounds_checks = true,
            .wrap_overflow => args.wrap_overflow = true,
            .no_float_checks => args.no_float_checks = true,
            .binary_format_elf => args.binary_format = .elf,
            .binary_format_mach => args.binary_format = .mach,
            .fast_float_conversions => args.fast_float_conversions = true,
            .use_avx => args.use_avx = true,
            .word_size_32 => args.word_size = 32,
            .word_size_64 => args.word_size = 64,
            .help => {
                try Self.printHelp(stdout);
                return error.HelpRequested;
            },
        }
    }

    if (!has_input_path) {
        try Self.printHelp(stdout);
        return error.InvalidArgs;
    }

    if (args.output_path.len == 0) {
        const stem = std.Io.Dir.path.stem(std.Io.Dir.path.basename(args.input_path));
        const extention = if (args.generate_object) ".o" else "";

        if (std.Io.Dir.path.dirname(args.input_path)) |dirname| {
            args.output_path = try arena.print("{s}/{s}{s}", .{ dirname, stem, extention });
        } else {
            args.output_path = try arena.print("{s}{s}", .{ stem, extention });
        }
    }

    return args;
}
