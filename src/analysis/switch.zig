const lib = @import("../root.zig");
const std = @import("std");

const Error = lib.analysis.Error;
const ast = lib.ast;

pub fn collectAllSwitchCases(program: *lib.ast.Program, state: *lib.State) Error!void {
    const State = struct {
        const SwitchCaseData = struct {
            value_ty: lib.Constant.Type,
            cases: *std.ArrayList(lib.ast.SwitchCase),
            case_set: *lib.ast.Switch.CaseSet,
            default_case: *?lib.Identifier,
        };

        data: ?SwitchCaseData,
        diagnostics: *lib.Diagnostics,
        gpa: std.mem.Allocator,

        const Self = @This();

        fn new(compiler_state: *lib.State) Self {
            return .{
                .data = null,
                .diagnostics = &compiler_state.diagnostics,
                .gpa = compiler_state.gpa,
            };
        }

        fn process(stmt: *lib.ast.Stmt, self: Self) Error!Self {
            switch (stmt.tag) {
                .@"switch" => |*s| {
                    return .{
                        .diagnostics = self.diagnostics,
                        .gpa = self.gpa,
                        .data = .{
                            .case_set = &s.case_set,
                            .cases = &s.cases,
                            .default_case = &s.default_case,
                            .value_ty = s.value.ty.toConstantType(),
                        },
                    };
                },
                .case => |case| {
                    if (self.data) |data| {
                        const casted_value = case.value.cast(data.value_ty);

                        if (data.case_set.get(case.value)) |existing| {
                            try self.diagnostics.add(.{
                                .stage = .analysis,
                                .message = "duplicate switch case value",
                                .span = case.header_span,
                                .labels = &.{.{ .message = "case in switch with same value here", .span = existing }},
                            });
                        }

                        try data.case_set.put(casted_value, case.header_span);
                        try data.cases.append(self.gpa, .{ .ident = case.label, .value = casted_value });
                    } else {
                        try self.diagnostics.addMessage(.analysis, "'case' outside of a switch", case.header_span);
                    }

                    return self;
                },
                .default_case => |case| {
                    if (self.data) |data| {
                        if (data.default_case.* != null) {
                            try self.diagnostics.addMessage(.analysis, "multiple 'default' cases in one switch", case.header_span);
                        } else {}
                    } else {
                        try self.diagnostics.addMessage(.analysis, "'default' outside of a switch", case.header_span);
                    }

                    return self;
                },
                else => return self,
            }
        }
    };

    var func_iter = program.functionIter();
    while (func_iter.next()) |func| {
        if (func.body) |body| {
            for (body) |item| {
                switch (item) {
                    .stmt => |s| try lib.analysis.recursivelyProcessStmt(State, s, State.new(state), State.process),
                    else => {},
                }
            }
        }
    }
}
