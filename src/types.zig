const lib = @import("root.zig");

pub const Type = union(enum) {
    int,
    long,
    uint,
    ulong,
    float,
    double,
    function: *FunctionType,

    pub fn toConstantType(self: Type) lib.Constant.Type {
        return switch (self) {
            .int => .int,
            .long => .long,
            .uint => .uint,
            .ulong => .ulong,
            .float => .float,
            .double => .double,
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
            .function => @panic("attempted to get size of function type"),
        };
    }

    pub fn alignment(self: Type) usize {
        return switch (self) {
            .int, .uint, .float => 4,
            .long, .ulong, .double => 8,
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
            .function => switch (other) {
                .function => self.function.eql(other.function),
                else => false,
            },
        };
    }

    pub fn notEql(self: Type, other: Type) bool {
        return !self.eql(other);
    }

    pub fn common(a: Type, b: Type) Type {
        if (a.eql(b)) {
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

    pub fn toAsmType(self: Type) lib.assembly.Type {
        return switch (self) {
            .int, .uint => .longword,
            .long, .ulong => .quadword,
            .float => .single,
            .double => .double,
            .function => @panic("attempted to convert function type to assembly.Type"),
        };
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
