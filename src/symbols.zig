const lib = @import("root.zig");

pub const Symbols = lib.Identifier.HashMap(Symbol);

pub const Scope = enum { global, local };

pub const Symbol = struct {
    attributes: SymbolAttributes,
    ty: lib.types.Type,
    declared_at: lib.Span,

    pub fn temporary(ty: lib.Type) Symbol {
        return .{
            .attributes = .local,
            .ty = ty,
            .declared_at = .{
                .start = 0,
                .end = 0,
                .source = .dummy(),
            },
        };
    }
};

pub const SymbolAttributes = union(enum) {
    function: struct { defined: bool, global: bool },
    static: struct { init: InitialValue, global: bool },
    local,

    pub fn isGlobal(self: SymbolAttributes) bool {
        return switch (self) {
            .function => |f| f.global,
            .static => |s| s.global,
            .local => false,
        };
    }

    pub fn isDefined(self: SymbolAttributes) bool {
        return switch (self) {
            .function => |f| f.defined,
            .static => true,
            .local => true,
        };
    }

    pub fn initialValue(self: SymbolAttributes) ?InitialValue {
        return switch (self) {
            .function => null,
            .static => |s| s.init,
            .local => null,
        };
    }
};

pub const InitialValue = union(enum) {
    pending: *lib.ast.Expr,
    constant: StaticInit,
    tentitive,
    none,
};

pub const StaticInit = union(enum) {
    int: i32,
    uint: u32,
    long: i64,
    ulong: u64,
    float: f32,
    double: f64,
    reference_to: struct {
        base: lib.Identifier,
        offset: i32,
    },

    pub fn fromConstant(constant: lib.Constant) StaticInit {
        return switch (constant) {
            .int => .{ .int = constant.int },
            .uint => .{ .uint = constant.uint },
            .long => .{ .long = constant.long },
            .ulong => .{ .ulong = constant.ulong },
            .float => .{ .float = constant.float },
            .double => .{ .double = constant.double },
        };
    }

    pub fn toConstant(self: StaticInit) lib.Constant {
        return switch (self) {
            .int => |i| .{ .int = i },
            .uint => |u| .{ .uint = u },
            .long => |l| .{ .long = l },
            .ulong => |ul| .{ .ulong = ul },
            .float => |f| .{ .float = f },
            .double => |d| .{ .double = d },
            .reference_to => @panic("cannot convert reference to constant"),
        };
    }

    pub fn castToType(self: StaticInit, to: lib.Type) ?StaticInit {
        return switch (self) {
            .reference_to => switch (to) {
                .pointer, .long, .ulong => self,
                else => null,
            },
            else => blk: {
                const constant = self.toConstant().castToType(to) orelse break :blk null;
                break :blk fromConstant(constant);
            },
        };
    }

    pub fn sizeBytes(self: StaticInit) usize {
        return switch (self) {
            .int, .uint, .float => 4,
            .long, .ulong, .double => 8,
            // only support x86_64
            .reference_to => 8,
        };
    }

    pub fn isZero(self: StaticInit) bool {
        return switch (self) {
            .int => |i| i == 0,
            .uint => |u| u == 0,
            .long => |l| l == 0,
            .ulong => |ul| ul == 0,
            .float => |f| f == 0.0,
            .double => |d| d == 0.0,
            .reference_to => false,
        };
    }

    pub fn isFloatingPoint(self: StaticInit) bool {
        return switch (self) {
            .float, .double => true,
            else => false,
        };
    }
};
