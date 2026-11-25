const lib = @import("../../root.zig");
const std = @import("std");
const assembly = lib.assembly;

const immediates = @import("immidiates.zig");
const operands = @import("operands.zig");
const stack = @import("stack.zig");

pub const Stage = struct {
    name: []const u8,
    run: *const fn (*assembly.Function, *lib.State) assembly.Error!void,
};

pub const stages = [_]Stage{
    .{ .name = "replace pseudoregisters", .run = stack.replacePseudoregisters },
};

pub fn applyFixups(program: *assembly.Program, state: *lib.State) assembly.Error!void {
    for (program.functions.items) |*func| {
        for (stages) |stage| {
            try stage.run(func, state);
        }
    }
}
