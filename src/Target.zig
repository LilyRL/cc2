const std = @import("std");
const lib = @import("root.zig");

pub const BinaryFormat = enum {
    elf,
    mach,
};

const Target = @This();

binary_format: BinaryFormat,
word_size: usize,
use_avx: bool,
accurate_float_conversions: bool,

pub fn decorateSymbol(self: Target, name: []const u8, global: bool, arena: std.mem.Allocator) lib.AllocError![]const u8 {
    if (self.binary_format == .mach and global) {
        return arena.print("_{s}", .{name});
    } else {
        return name;
    }
}

pub fn localLabel(self: Target, name: []const u8, arena: std.mem.Allocator) lib.AllocError![]const u8 {
    return switch (self.binary_format) {
        .elf => arena.print(".L{s}", .{name}),
        .mach => arena.print("L{s}", name),
    };
}

pub fn globalDirective(self: Target, name: []const u8, global: bool, arena: std.mem.Allocator) lib.AllocError![]const u8 {
    if (global) {
        return switch (self.binary_format) {
            .mach => arena.print(".globl _{s}", .{name}),
            .elf => arena.print(".globl {s}", .{name}),
        };
    } else {
        return switch (self.binary_format) {
            .mach => arena.print(".private_extern {s}", .{name}),
            .elf => name,
        };
    }
}
