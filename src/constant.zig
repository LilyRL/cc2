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

        pub fn isInteger(self: Type) bool {
            return switch (self) {
                .int, .uint, .long, .ulong => true,
                .float, .double => false,
            };
        }

        pub fn isSignedInteger(self: Type) bool {
            return switch (self) {
                .int, .long => true,
                .uint, .ulong, .float, .double => false,
            };
        }

        pub fn sizeBytes(self: Type) usize {
            return switch (self) {
                .int, .uint, .float => 4,
                .long, .ulong, .double => 8,
            };
        }

        pub fn commonType(a: Type, b: Type) Type {
            if (a == b) {
                return a;
            } else if (a == .double or b == .double) {
                return .double;
            } else if (a == .float or b == .float) {
                return .float;
            } else if (a.sizeBytes() == b.sizeBytes()) {
                return if (a.isSignedInteger()) b else a;
            } else {
                return if (a.sizeBytes() > b.sizeBytes()) a else b;
            }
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
            .int => .{ .int = truncateToSigned(i32, self.toInt()) },
            .uint => .{ .uint = truncateToUnsigned(u32, self.toInt()) },
            .long => .{ .long = truncateToSigned(i64, self.toInt()) },
            .ulong => .{ .ulong = truncateToUnsigned(u64, self.toInt()) },
            .float => .{ .float = switch (self) {
                .int => |v| @as(f32, @floatFromInt(v)),
                .uint => |v| @as(f32, @floatFromInt(v)),
                .long => |v| @as(f32, @floatFromInt(v)),
                .ulong => |v| @as(f32, @floatFromInt(v)),
                .float => |v| v,
                .double => |v| @floatCast(v),
            } },
            .double => .{ .double = self.toFloat() },
        };
    }

    pub fn castToType(self: Constant, to: lib.Type) ?Constant {
        return switch (to) {
            .int => self.cast(.int),
            .uint => self.cast(.uint),
            .long => self.cast(.long),
            .ulong => self.cast(.ulong),
            .float => self.cast(.float),
            .double => self.cast(.double),
            .pointer => {
                if (self.isEqToNullPtr()) {
                    return .{ .ulong = 0 };
                } else {
                    return null;
                }
            },
            .function => null,
        };
    }

    fn truncateToUnsigned(comptime T: type, value: i128) T {
        return @truncate(@as(u128, @bitCast(value)));
    }

    fn truncateToSigned(comptime T: type, value: i128) T {
        const U = switch (@bitSizeOf(T)) {
            32 => u32,
            64 => u64,
            else => @compileError("unsupported constant integer width"),
        };
        const truncated: U = @truncate(@as(u128, @bitCast(value)));
        return @bitCast(truncated);
    }

    pub fn fromInt(int: u32, result_type: Type) Constant {
        return switch (result_type) {
            .int => .{ .int = @intCast(int) },
            .uint => .{ .uint = int },
            .long => .{ .long = @intCast(int) },
            .ulong => .{ .ulong = @intCast(int) },
            .float => .{ .float = @floatFromInt(int) },
            .double => .{ .double = @floatFromInt(int) },
        };
    }

    pub fn toInt(self: Constant) i128 {
        return switch (self) {
            .int => self.int,
            .uint => self.uint,
            .long => self.long,
            .ulong => self.ulong,
            .float => @intFromFloat(self.float),
            .double => @intFromFloat(self.double),
        };
    }

    pub fn toFloat(self: Constant) f64 {
        return switch (self) {
            .int => @floatFromInt(self.int),
            .uint => @floatFromInt(self.uint),
            .long => @floatFromInt(self.long),
            .ulong => @floatFromInt(self.ulong),
            .float => self.float,
            .double => self.double,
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
        const common_type = lib.Type.common(self.ty(), other.ty()).toConstantType();
        return .{ self.cast(common_type), other.cast(common_type) };
    }

    pub fn ty(self: Constant) lib.Type {
        return switch (self) {
            .int => .int,
            .uint => .uint,
            .long => .long,
            .ulong => .ulong,
            .float => .float,
            .double => .double,
        };
    }

    pub fn isZero(self: Constant) bool {
        return switch (self) {
            .int => self.int == 0,
            .uint => self.uint == 0,
            .long => self.long == 0,
            .ulong => self.ulong == 0,
            .float => self.float == 0.0,
            .double => self.double == 0.0,
        };
    }

    pub fn isNegative(self: Constant) bool {
        return switch (self) {
            .int => self.int < 0,
            .uint => false,
            .long => self.long < 0,
            .ulong => false,
            .float => self.float < 0.0,
            .double => self.double < 0.0,
        };
    }

    /// does this constant compare equal to a null ptr, and thusly is it able to be compared to a null ptr without a compiler error.
    /// true for integers equal to zero
    pub fn isEqToNullPtr(self: Constant) bool {
        return switch (self) {
            .int => self.int == 0,
            .uint => self.uint == 0,
            .long => self.long == 0,
            .ulong => self.ulong == 0,
            .float => false,
            .double => false,
        };
    }
};
