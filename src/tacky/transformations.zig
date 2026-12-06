const std = @import("std");
const lib = @import("../root.zig");
const tacky = lib.tacky;

pub const Error = lib.AllocError;

pub const Stage = struct {
    name: []const u8,
    run: *const fn (*tacky.Program, *lib.State) Error!void,
};

pub const stages = [_]Stage{
    .{ .name = "add return zero", .run = addReturnZero },
};

pub fn applyTransformations(program: *tacky.Program, state: *lib.State) Error!void {
    for (stages) |stage| try stage.run(program, state);
}

pub fn addReturnZero(program: *tacky.Program, state: *lib.State) Error!void {
    for (program.declarations.items) |*decl| {
        switch (decl.*) {
            .function => |*f| {
                var source = lib.CodeSource.dummy();
                if (f.body.lastPtr()) |last| {
                    source = last.span.source;

                    if (last.tag == .ret) {
                        continue;
                    }
                }

                try f.body.append(state.gpa, .{
                    .span = .{ .source = source, .start = 0, .end = 0 },
                    .tag = .{ .ret = .{ .constant = .{ .int = 0 } } },
                });
            },
            .variable => {},
        }
    }
}
