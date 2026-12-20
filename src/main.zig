const lib = @import("root.zig");
const std = @import("std");

const Io = std.Io;

pub fn main(init: std.process.Init) lib.CompilerArgs.Error!u8 {
    const io = init.io;

    var out_buffer: [4096]u8 = undefined;
    var buffered_out = Io.File.stdout().writer(io, &out_buffer);
    const stdout = &buffered_out.interface;
    defer stdout.flush() catch {};

    var err_buffer: [1024]u8 = undefined;
    var buffered_err = Io.File.stderr().writer(io, &err_buffer);
    const stderr = &buffered_err.interface;
    defer stderr.flush() catch {};

    var args = try lib.CompilerArgs.parse(init.minimal.args, init.gpa, init.arena.allocator(), stdout, stderr);
    defer args.deinit(init.gpa);

    lib.harness.run(init.gpa, init.arena.allocator(), init.io, args, stdout, stderr) catch return 1;
    return 0;
}
