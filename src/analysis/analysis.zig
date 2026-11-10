const std = @import("std");
const lib = @import("../root.zig");

const declarations = @import("declarations.zig");

pub const AnalysisError = error{ OutOfMemory, Invalid };
pub fn runAnalysis(program: *lib.ast.Program, state: *lib.State) AnalysisError!void {
    try declarations.resolveAllIdentifiers(program, state);

    if (!state.diagnostics.isEmpty()) {
        return AnalysisError.Invalid;
    }
}
