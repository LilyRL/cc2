const std = @import("std");
const lib = @import("root.zig");

pub const Builtin = enum(usize) {
    is_nan = 0,
    is_inf = 1,
};

const Error = error{ OutOfMemory, Invalid };

pub const BuiltinInfo = struct {
    is_valid_args: *const fn ([]lib.Type, ExpansionContext) bool,
    body: *const fn ([]lib.ast.FunctionParameter, std.mem.Allocator) lib.ast.Block,
    return_type: lib.Type,
};

const str_to_builtin: std.StaticStringMap(Builtin) = .initComptime(.{
    .{ "isnan", .is_nan },
    .{ "__builtin_isnan", .is_nan },
    .{ "isinf", .is_inf },
    .{ "__builtin_isinf", .is_inf },
});

const infos: []BuiltinInfo = .{
    // is_nan
    BuiltinInfo{},
};

const ExpansionContext = struct {
    span: lib.Span,
    diagnostics: *lib.Diagnostics,

    fn report(self: ExpansionContext, str: []const u8) Error!void {
        try self.diagnostics.addMessage(.builtin, str, self.span);
    }
};

fn isnan_is_valid_args(types: []lib.Type, ctx: ExpansionContext) bool {
    if (types.len == 1 and types[0].isFloatingPoint()) {
        return true;
    } else {
        ctx.report("builtin isnan requires a single floating point arguement");
    }
}
