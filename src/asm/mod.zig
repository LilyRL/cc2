const std = @import("std");
const lib = @import("../root.zig");

const helper = @import("helper.zig");
const lowering = @import("lowering.zig");
pub const fixups = @import("fixups/mod.zig");
pub const emission = @import("emission.zig");

pub const Error = lib.AllocError;
pub const lowerProgram = lowering.lowerProgram;

pub fn canFitInI32(n: i64) bool {
    return n >= std.math.minInt(i32) and n <= std.math.maxInt(i32);
}

pub const Program = struct {
    constants: ConstantMap,
    functions: std.ArrayList(Function),
    variables: std.ArrayList(StaticVariable),

    pub fn deinit(self: *Program, gpa: std.mem.Allocator) void {
        for (self.functions.items) |*function| {
            function.instructions.deinit(gpa);
        }
        self.functions.deinit(gpa);
        self.variables.deinit(gpa);
        self.constants.deinit();
    }
};

pub const ConstantMap = std.HashMap(lib.Constant, StaticConstant, ConstantContext, 80);

const ConstantContext = struct {
    pub fn hash(_: ConstantContext, constant: lib.Constant) u64 {
        return switch (constant) {
            .int => |v| hashConstantValue(i32, .int, v),
            .uint => |v| hashConstantValue(u32, .uint, v),
            .long => |v| hashConstantValue(i64, .long, v),
            .ulong => |v| hashConstantValue(u64, .ulong, v),
            .float => |v| hashConstantValue(u32, .float, @bitCast(v)),
            .double => |v| hashConstantValue(u64, .double, @bitCast(v)),
        };
    }

    pub fn eql(_: ConstantContext, a: lib.Constant, b: lib.Constant) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .float => |v| @as(u32, @bitCast(v)) == @as(u32, @bitCast(b.float)),
            .double => |v| @as(u64, @bitCast(v)) == @as(u64, @bitCast(b.double)),
            else => std.meta.eql(a, b),
        };
    }

    fn hashConstantValue(comptime T: type, tag: lib.Constant.Type, value: T) u64 {
        var hasher = std.hash.Wyhash.init(@backingInt(tag));
        hasher.update(std.mem.asBytes(&value));
        return hasher.final();
    }
};

pub const Type = enum {
    longword,
    quadword,
    single,
    double,

    pub fn sizeBytes(self: Type) usize {
        return switch (self) {
            .longword, .single => 4,
            .quadword, .double => 8,
        };
    }

    pub fn alignment(self: Type) usize {
        return self.sizeBytes();
    }

    pub fn isFloat(self: Type) bool {
        return self == .single or self == .double;
    }
};

pub const TopLevel = union(enum) {
    func: Function,
    variable: StaticVariable,
    constant: StaticConstant,
};

pub const Function = struct {
    name: lib.Identifier,
    instructions: std.ArrayList(Instruction),
    global: bool,
};

pub const StaticVariable = struct {
    name: lib.Identifier,
    init: lib.symbols.StaticInit,
    alignment: usize,
    global: bool,
};

pub const StaticConstant = struct {
    name: lib.Identifier,
    init: lib.symbols.StaticInit,
    alignment: usize,
};

pub const Operand = union(enum) {
    imm: i64,
    reg: Register,
    pseudo: lib.Identifier,
    data: lib.Identifier,
    constant: lib.Identifier,
    memory: struct { reg: Register, offset: i32 },

    pub fn stack(offset: i32) Operand {
        return .{ .memory = .{ .reg = .base_pointer, .offset = offset } };
    }

    pub fn isMemory(self: Operand) bool {
        return switch (self) {
            .memory, .data, .constant => true,
            else => false,
        };
    }
};

pub const Register = enum {
    ax,
    cx,
    dx,
    di,
    si,
    r8,
    r9,
    r10,
    r11,
    r12,
    r13,
    r14,
    r15,
    xmm0,
    xmm1,
    xmm2,
    xmm3,
    xmm4,
    xmm5,
    xmm6,
    xmm7,
    xmm8,
    xmm9,
    xmm10,
    xmm11,
    xmm12,
    xmm13,
    xmm14,
    xmm15,
    stack_pointer,
    base_pointer,

    pub fn xmmNumber(self: Register) ?u8 {
        return switch (self) {
            .xmm0 => 0,
            .xmm1 => 1,
            .xmm2 => 2,
            .xmm3 => 3,
            .xmm4 => 4,
            .xmm5 => 5,
            .xmm6 => 6,
            .xmm7 => 7,
            .xmm8 => 8,
            .xmm9 => 9,
            .xmm10 => 10,
            .xmm11 => 11,
            .xmm12 => 12,
            .xmm13 => 13,
            .xmm14 => 14,
            .xmm15 => 15,
            else => null,
        };
    }
};

pub const BinOp = enum {
    add,
    sub,
    mul,
    fdiv,
    sar,
    sal,
    shr,
    shl,
    bit_and,
    bit_xor,
    bit_or,
    eq,
    ne,
    gt,
    ge,

    pub fn isShift(op: BinOp) bool {
        return switch (op) {
            .sar, .sal, .shr, .shl => true,
            else => false,
        };
    }

    pub fn cantHaveLargeImm(op: BinOp) bool {
        return switch (op) {
            .add, .sub, .mul, .bit_or, .bit_and, .bit_xor => true,
            else => false,
        };
    }

    pub fn floatOpStr(self: BinOp) ?[]const u8 {
        return switch (self) {
            .add => "add",
            .sub => "sub",
            .mul => "mul",
            .fdiv => "div",
            else => null,
        };
    }

    pub fn intOpStr(self: BinOp) ?[]const u8 {
        return switch (self) {
            .add, .sub, .sal, .sar, .shl, .shr => @tagName(self),
            .mul => "imul",
            .bit_and => "and",
            .bit_xor => "xor",
            .bit_or => "or",
            else => null,
        };
    }

    pub fn srcSize(self: BinOp) ?usize {
        return if (self.isShift()) 1 else null;
    }
};

pub const UnaryOp = enum { bit_not, negate, not };

pub const CondCode = enum {
    eq, // equal
    ne, // not equal
    gt, // signed   and a > b
    ge, // signed   and a >= b
    lt, // signed   and a < b
    le, // signed   and a <= b
    a, //  unsigned and a > b
    ae, // unsigned and a >= b
    b, //  unsigned and a < b
    be, // unsigned and a <= b
    p, // parity
    np, // not parity

    pub fn format(self: CondCode) []const u8 {
        return switch (self) {
            .eq => "e",
            .ne => "ne",
            .lt => "l",
            .gt => "g",
            .le => "le",
            .ge => "ge",
            .a => "a",
            .ae => "ae",
            .b => "b",
            .be => "be",
            .p => "p",
            .np => "np",
        };
    }
};

pub const Instruction = struct {
    pub const Tag = union(enum) {
        lea: struct { ty: Type, src: Operand, dst: Operand },
        mov: struct { ty: Type, src: Operand, dst: Operand },
        movsx: struct { src: Operand, dst: Operand },
        movzx: struct { src: Operand, dst: Operand },
        unary: struct { ty: Type, operator: UnaryOp, operand: Operand },
        binary: struct { ty: Type, operator: BinOp, src: Operand, dst: Operand },
        zero_out: struct { ty: Type, operand: Operand },
        cmp: struct { ty: Type, lhs: Operand, rhs: Operand },
        // signed integers
        idiv: struct { ty: Type, operand: Operand },
        // unsigned integers
        div: struct { ty: Type, operand: Operand },
        cdq: Type,
        label: lib.Identifier,
        jump: lib.Identifier,
        jump_cc: struct { cc: CondCode, target: lib.Identifier },
        set_cc: struct { cc: CondCode, operand: Operand },
        push: Operand,
        call: lib.Identifier,
        comment: []const u8,
        convert: struct { src: Operand, src_ty: Type, dst: Operand, dst_ty: Type },
        ret,
    };

    tag: Tag,
    span: lib.Span,
};
