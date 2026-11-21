const lib = @import("../root.zig");
const std = @import("std");

const Error = lib.analysis.Error;

pub fn collectAllSwitchCases(program: *lib.ast.Program, state: *lib.State) Error!void {
    const Collector = struct {
        const SwitchCaseData = struct {
            value_ty: lib.Constant.Type,
            cases: *std.ArrayList(lib.ast.SwitchCase),
            case_set: *lib.ast.Switch.CaseSet,
            default_case: *?lib.Identifier,
        };

        data: ?SwitchCaseData,
        diagnostics: *lib.Diagnostics,
        allocator: std.mem.Allocator,

        const Self = @This();

        fn new(compiler_state: *lib.State) Self {
            return .{
                .data = null,
                .diagnostics = &compiler_state.diagnostics,
                .allocator = compiler_state.arena,
            };
        }

        fn process(self: *Self, stmt: *lib.ast.Stmt) Error!void {
            switch (stmt.tag) {
                .@"switch" => |*s| {
                    const previous = self.data;
                    self.data = .{
                        .case_set = &s.case_set,
                        .cases = &s.cases,
                        .default_case = &s.default_case,
                        .value_ty = s.value.ty.toConstantType(),
                    };

                    try self.process(s.body);

                    self.data = previous;
                },
                .case => |case| {
                    if (self.data) |data| {
                        const casted_value = case.value.cast(data.value_ty);

                        if (data.case_set.get(casted_value)) |existing| {
                            try self.diagnostics.add(.{
                                .stage = .analysis,
                                .message = "duplicate switch case value",
                                .span = case.header_span,
                                .labels = &.{.{ .message = "case in switch with same value here", .span = existing }},
                            });
                        } else {
                            try data.case_set.put(casted_value, case.header_span);
                        }

                        try data.cases.append(self.allocator, .{ .ident = case.label, .value = casted_value });
                    } else {
                        try self.diagnostics.addMessage(.analysis, "'case' outside of a switch", case.header_span);
                    }

                    try self.process(case.stmt);
                },
                .default_case => |case| {
                    if (self.data) |data| {
                        if (data.default_case.* != null) {
                            try self.diagnostics.addMessage(.analysis, "multiple 'default' cases in one switch", case.header_span);
                        } else {
                            data.default_case.* = case.label;
                        }
                    } else {
                        try self.diagnostics.addMessage(.analysis, "'default' outside of a switch", case.header_span);
                    }

                    try self.process(case.stmt);
                },
                .label => |l| try self.process(l.stmt),
                .@"for" => |f| try self.process(f.body),
                .@"if" => |i| {
                    try self.process(i.if_true);
                    if (i.if_false) |if_false| try self.process(if_false);
                },
                .compound => |block| {
                    for (block) |item| {
                        switch (item) {
                            .stmt => |s| try self.process(s),
                            .decl => {},
                        }
                    }
                },
                .@"while", .do_while => |w| try self.process(w.body),
                .@"return", .expr, .null, .goto, .@"break", .@"continue" => {},
            }
        }
    };

    var func_iter = program.functionIter();
    while (func_iter.next()) |func| {
        if (func.body) |body| {
            var collector = Collector.new(state);
            for (body) |item| {
                switch (item) {
                    .stmt => |s| try collector.process(s),
                    .decl => {},
                }
            }
        }
    }
}
