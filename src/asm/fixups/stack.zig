const lib = @import("../../root.zig");
const assembly = lib.assembly;

pub fn replacePseudoregisters(function: *assembly.Function, state: *lib.State) assembly.Error!void {
    var bytes_allocated: usize = 0;
    var map = lib.Identifier.HashMap(i32).init(state.gpa);
    defer map.deinit();

    // zig oh zig why is there no easier way to do this... it's not quite so bad in rust
    for (function.instructions.items) |*instruction| {
        switch (instruction.tag) {
            .lea => |*i| {
                try replacePseudoOperand(&i.src, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.dst, &map, state, &bytes_allocated);
            },
            .mov => |*i| {
                try replacePseudoOperand(&i.src, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.dst, &map, state, &bytes_allocated);
            },
            .movsx => |*i| {
                try replacePseudoOperand(&i.src, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.dst, &map, state, &bytes_allocated);
            },
            .movzx => |*i| {
                try replacePseudoOperand(&i.src, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.dst, &map, state, &bytes_allocated);
            },
            .binary => |*i| {
                try replacePseudoOperand(&i.src, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.dst, &map, state, &bytes_allocated);
            },
            .cmp => |*i| {
                try replacePseudoOperand(&i.lhs, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.rhs, &map, state, &bytes_allocated);
            },
            .idiv => |*i| try replacePseudoOperand(&i.operand, &map, state, &bytes_allocated),
            .div => |*i| try replacePseudoOperand(&i.operand, &map, state, &bytes_allocated),
            .set_cc => |*i| try replacePseudoOperand(&i.operand, &map, state, &bytes_allocated),
            .push => |*operand| try replacePseudoOperand(operand, &map, state, &bytes_allocated),
            .unary => |*i| try replacePseudoOperand(&i.operand, &map, state, &bytes_allocated),
            .zero_out => |*i| try replacePseudoOperand(&i.operand, &map, state, &bytes_allocated),
            .convert => |*i| {
                try replacePseudoOperand(&i.src, &map, state, &bytes_allocated);
                try replacePseudoOperand(&i.dst, &map, state, &bytes_allocated);
            },
            .cdq, .label, .jump, .jump_cc, .call, .comment, .ret => {},
        }
    }

    try allocateStackSpace(function, bytes_allocated, state);
}

fn replacePseudoOperand(
    op: *assembly.Operand,
    map: *lib.Identifier.HashMap(i32),
    state: *lib.State,
    bytes_allocated: *usize,
) lib.AllocError!void {
    switch (op.*) {
        .pseudo => |ident| {
            if (map.get(ident)) |offset| {
                op.* = .stack(offset);
                return;
            }

            const data = state.symbols.get(ident) orelse
                @panic("every pseudo-register must have a symbol");

            if (data.attributes == .static) {
                const global = data.attributes.isGlobal();
                const name = ident.str;
                const decorated = try state.target.decorateSymbol(name, global, state.arena);
                op.* = .{ .data = try state.identifiers.create(decorated) };
                return;
            }

            const ty = data.ty.toAsmType();
            const size = ty.sizeBytes();
            const alignment = ty.alignment();
            bytes_allocated.* = lib.utils.align_to(bytes_allocated.*, alignment);
            bytes_allocated.* += size;

            const offset: i32 = -@as(i32, @intCast(bytes_allocated.*));
            try map.put(ident, offset);
            op.* = .stack(offset);
        },
        else => {},
    }
}

pub fn allocateStackSpace(function: *assembly.Function, bytes_required: usize, state: *lib.State) assembly.Error!void {
    // 8 extra bytes for return address that call pushes
    const aligned = lib.utils.align_to(bytes_required + 8, 16);
    const instruction = assembly.Instruction{
        .tag = .{ .binary = .{
            .ty = .quadword,
            .operator = .sub,
            .src = .{ .imm = @intCast(aligned) },
            .dst = .{ .reg = .stack_pointer },
        } },
        .span = .dummy(),
    };
    try function.instructions.insert(state.gpa, 0, instruction);
}
