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
};
pub const StorageClass = enum { static, @"extern", none };

pub const FunctionType = struct {
    parameters: []Type,
    defined: bool,
    return_type: Type,
};
