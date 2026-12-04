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

pub fn writeDecoratedSymbol(self: Target, name: []const u8, global: bool, writer: *std.Io.Writer) lib.WriterError!void {
    if (self.binary_format == .mach and global) {
        try writer.print("_{s}", .{name});
    } else {
        try writer.writeAll(name);
    }
}

pub fn decorateSymbol(self: Target, name: []const u8, global: bool, arena: std.mem.Allocator) lib.AllocError![]const u8 {
    if (self.binary_format == .mach and global) {
        return arena.print("_{s}", .{name});
    } else {
        return name;
    }
}

pub fn writeLocalLabel(self: Target, name: []const u8, writer: *std.Io.Writer) lib.WriterError!void {
    switch (self.binary_format) {
        .elf => try writer.print(".L{s}", .{name}),
        .mach => try writer.print("L{s}", .{name}),
    }
}

pub fn writeGlobalDirective(self: Target, name: []const u8, global: bool, writer: *std.Io.Writer) lib.WriterError!void {
    try writer.writeAll("    ");
    if (global) {
        switch (self.binary_format) {
            .mach => try writer.print(".globl _{s}", .{name}),
            .elf => try writer.print(".globl {s}", .{name}),
        }
    } else {
        switch (self.binary_format) {
            .mach => try writer.print(".private_extern {s}", .{name}),
            .elf => try writer.writeAll(name),
        }
    }
    try writer.writeAll("\n");
}
