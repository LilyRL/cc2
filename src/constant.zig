const std = @import("std");
const lib = @import("root.zig");

pub const Constant = union(Constant.Type) {
    int: i32,
    uint: u32,
    long: i64,
    ulong: u64,
    float: f32,
    double: f64,

    pub const Type = enum {
        int,
        uint,
        long,
        ulong,
        float,
        double,

        pub fn is_integer(self: Type) bool {
            return switch (self) {
                .int, .uint, .long, .ulong => true,
                .float, .double => false,
            };
        }
    };

    pub fn fmt(self: Constant, writer: anytype) lib.WriterError!void {
        switch (self) {
            .int => try writer.print("int({d})", .{self.int}),
            .uint => try writer.print("uint({d})", .{self.uint}),
            .long => try writer.print("long({d})", .{self.long}),
            .ulong => try writer.print("ulong({d})", .{self.ulong}),
            .float => try writer.print("float({d})", .{self.float}),
            .double => try writer.print("double({d})", .{self.double}),
        }
    }

    pub fn cast(self: Constant, to: Type) Constant {
        return switch (to) {
            .int => .{ .int = @intCast(self.toInt()) },
            .uint => .{ .uint = @intCast(self.toInt()) },
            .long => .{ .long = @intCast(self.toInt()) },
            .ulong => .{ .ulong = @intCast(self.toInt()) },
            .float => .{ .float = @floatCast(self.toFloat()) },
            .double => .{ .double = @floatCast(self.toFloat()) },
        };
    }

    pub fn addOne(self: Constant) Constant {
        return switch (self) {
            .int => .{ .int = self.int + 1 },
            .uint => .{ .uint = self.uint + 1 },
            .long => .{ .long = self.long + 1 },
            .ulong => .{ .ulong = self.ulong + 1 },
            .float => .{ .float = self.float + 1.0 },
            .double => .{ .double = self.double + 1.0 },
        };
    }

    pub fn subOne(self: Constant) Constant {
        return switch (self) {
            .int => .{ .int = self.int - 1 },
            .uint => .{ .uint = self.uint - 1 },
            .long => .{ .long = self.long - 1 },
            .ulong => .{ .ulong = self.ulong - 1 },
            .float => .{ .float = self.float - 1.0 },
            .double => .{ .double = self.double - 1.0 },
        };
    }

    pub fn toCommonPair(self: Constant, other: Constant) struct { Constant, Constant } {
        if (std.meta.activeTag(self) == std.meta.activeTag(other)) {
            return .{ self, other };
        } else if (std.meta.activeTag(self).isInteger() and std.meta.activeTag(other).isInteger()) {
            return .{ self.cast(.long), other.cast(.long) };
        } else if (std.meta.activeTag(self) == .double or std.meta.activeTag(other) == .double) {
            return .{ self.cast(.double), other.cast(.double) };
        } else {
            return .{ self.cast(.float), other.cast(.float) };
        }
    }
};
