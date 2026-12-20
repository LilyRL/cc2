const lib = @import("root.zig");
const std = @import("std");

pub const Type = union(enum) {
    int,
    long,
    uint,
    ulong,
    float,
    double,
    pointer: *Type,
    function: *FunctionType,

    pub fn toConstantType(self: Type) lib.Constant.Type {
        return switch (self) {
            .int => .int,
            .long => .long,
            .uint => .uint,
            .ulong => .ulong,
            .float => .float,
            .double => .double,
            .pointer => .ulong,
            .function => @panic("attempted to convert function type to constant type"),
        };
    }

    pub fn isFloatingPoint(self: Type) bool {
        return switch (self) {
            .float, .double => true,
            else => false,
        };
    }

    pub fn isInteger(self: Type) bool {
        return switch (self) {
            .int, .long, .uint, .ulong => true,
            else => false,
        };
    }

    pub fn isSignedInteger(self: Type) bool {
        return switch (self) {
            .int, .long => true,
            else => false,
        };
    }

    pub fn isUnsignedInteger(self: Type) bool {
        return switch (self) {
            .uint, .ulong => true,
            else => false,
        };
    }

    pub fn sizeBytes(self: Type) usize {
        return switch (self) {
            .int => 4,
            .long => 8,
            .uint => 4,
            .ulong => 8,
            .float => 4,
            .double => 8,
            .pointer => 8,
            .function => @panic("attempted to get size of function type"),
        };
    }

    pub fn alignment(self: Type) usize {
        return switch (self) {
            .int, .uint, .float => 4,
            .long, .ulong, .double => 8,
            .pointer => 8,
            .function => @panic("attempted to get alignment of function type"),
        };
    }

    pub fn eql(self: Type, other: Type) bool {
        return switch (self) {
            .int => other == .int,
            .long => other == .long,
            .uint => other == .uint,
            .ulong => other == .ulong,
            .float => other == .float,
            .double => other == .double,
            .pointer => switch (other) {
                .pointer => self.pointer.eql(other.pointer.*),
                else => false,
            },
            .function => switch (other) {
                .function => self.function.eql(other.function),
                else => false,
            },
        };
    }

    pub fn notEql(self: Type, other: Type) bool {
        return !self.eql(other);
    }

    pub fn toAsmType(self: Type) lib.assembly.Type {
        return switch (self) {
            .int, .uint => .longword,
            .long, .ulong => .quadword,
            .float => .single,
            .double => .double,
            .pointer => .quadword,
            .function => @panic("attempted to convert function type to assembly.Type"),
        };
    }

    pub fn isArithmetic(self: Type) bool {
        return switch (self) {
            .int, .long, .uint, .ulong, .float, .double => true,
            else => false,
        };
    }

    pub fn isLogical(self: Type) bool {
        return switch (self) {
            .function => false,
            else => true,
        };
    }

    pub fn isPointer(self: Type) bool {
        return switch (self) {
            .pointer => true,
            else => false,
        };
    }

    pub fn isPointerOrInteger(self: Type) bool {
        return self.isPointer() or self.isInteger();
    }
};
pub const StorageClass = enum { static, @"extern", none };

pub const FunctionType = struct {
    parameters: []Type,
    defined: bool,
    return_type: Type,

    pub fn eql(self: *FunctionType, other: *FunctionType) bool {
        if (self.defined != other.defined) return false;
        if (self.return_type.notEql(other.return_type)) return false;
        if (!lib.utils.customEql(Type, self.parameters, other.parameters)) return false;

        return true;
    }
};

test "pointers aren't arithmetic" {
    const pointer_type = Type.pointer(&Type.int);
    try std.testing.expect(!pointer_type.isArithmetic());
}

test "functions aren't arithmetic" {
    const function_type = Type.function(&FunctionType{
        .parameters = &[_]Type{ .int, .float },
        .defined = true,
        .return_type = .int,
    });
    try std.testing.expect(!function_type.isArithmetic());
}
