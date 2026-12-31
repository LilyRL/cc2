const std = @import("std");
const lib = @import("cc2");
const AllocError = lib.AllocError;

const generator = @import("generator.zig");
const Formatter = @import("Formatter.zig");
const Tester = @import("Tester.zig");

const prelude = @embedFile("prelude.c");

pub fn main(init: std.process.Init) !void {
    const num_threads = try std.Thread.getCpuCount() - 2;
    var tester = Tester{ .gpa = init.gpa, .io = init.io, .num_runs = 500 };
    try tester.run(num_threads);
}

const Err = lib.AllocError || lib.WriterError;
pub fn randomProgram(arena: std.mem.Allocator, gpa: std.mem.Allocator, out: *std.Io.Writer, seed: u64) Err!void {
    try out.writeAll(prelude);

    var xoshiro = std.Random.Xoshiro256.init(seed);
    const rng = xoshiro.random();

    const program = try generator.randomProgram(arena, gpa, rng) orelse return;
    const formatter = Formatter{
        .rng = rng,
        .arena = arena,
        .out = out,
    };

    try formatter.program(program);
}
