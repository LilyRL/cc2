const std = @import("std");
const lib = @import("root.zig");
const Identifier = @This();

str: []const u8,

pub fn eql(a: Identifier, b: Identifier) bool {
    return std.mem.eql(u8, a.str, b.str);
}

pub fn lessThan(a: Identifier, b: Identifier) bool {
    return std.mem.lessThan(u8, a.str, b.str);
}

pub const Context = struct {
    pub fn hash(_: Context, key: Identifier) u64 {
        return std.hash.Wyhash.hash(0, key.str);
    }

    pub fn eql(_: Context, a: Identifier, b: Identifier) bool {
        return a.eql(b);
    }
};

pub fn HashMap(comptime V: type) type {
    return std.HashMap(Identifier, V, Context, std.hash_map.default_max_load_percentage);
}

pub const Interner = struct {
    strings: std.StringHashMapUnmanaged(void),
    // the number of identifiers with this name that have been created already
    unique_identifier_counts: std.StringHashMapUnmanaged(u32),
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,

    pub fn init(arena: std.mem.Allocator, gpa: std.mem.Allocator) Interner {
        return .{
            .arena = arena,
            .strings = std.StringHashMapUnmanaged(void).empty,
            .unique_identifier_counts = std.StringHashMapUnmanaged(u32).empty,
            .gpa = gpa,
        };
    }

    fn intern(self: *Interner, owned: []const u8) lib.AllocError!Identifier {
        if (self.strings.getKey(owned)) |existing| {
            return .{ .str = existing };
        }
        try self.strings.put(self.gpa, owned, {});
        return .{ .str = owned };
    }

    pub fn create(self: *Interner, s: []const u8) lib.AllocError!Identifier {
        if (self.strings.getKey(s)) |existing| {
            return .{ .str = existing };
        }
        return self.intern(try self.arena.dupe(u8, s));
    }

    fn randId(self: *Interner, s: []const u8) lib.AllocError!u32 {
        const ptr = self.unique_identifier_counts.getPtr(s);
        if (ptr) |count_ptr| {
            const count = count_ptr.*;
            count_ptr.* += 1;
            return count;
        } else {
            try self.unique_identifier_counts.put(self.gpa, s, 1);
            return 0;
        }
    }

    pub fn random(self: *Interner, s: []const u8) lib.AllocError!Identifier {
        const N: usize = 62;
        const CHARS: *const [N]u8 = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";

        var n = try self.randId(s);
        var output_len: usize = 0;
        var output: [10]u8 = undefined;

        if (n == 0) {
            output[0] = '0';
            output_len = 1;
        }

        while (n != 0) {
            const q = n % N;
            n /= N;

            output[output_len] = CHARS[q];
            output_len += 1;
        }

        const buf = try self.arena.alloc(u8, s.len + output_len + 1);
        std.mem.copyForwards(u8, buf, s);
        buf[s.len] = '.';
        std.mem.copyForwards(u8, buf[s.len + 1 ..], output[0..output_len]);

        return self.intern(buf);
    }

    pub fn addPrefix(self: *Interner, base: []const u8, prefix: []const u8) lib.AllocError!Identifier {
        const new_str = try self.arena.print("{s}.{s}", .{ prefix, base });
        return self.intern(new_str);
    }

    pub fn makeUniqueSuffix(self: *Interner, base: []const u8, suffix: []const u8) lib.AllocError!Identifier {
        const new_str = try self.arena.print("{s}.{s}", .{ base, suffix });
        return self.random(new_str);
    }

    pub fn addSuffix(self: *Interner, base: []const u8, suffix: []const u8) lib.AllocError!Identifier {
        const new_str = try self.arena.print("{s}.{s}", .{ base, suffix });
        return self.intern(new_str);
    }

    pub fn deinit(self: *Interner) void {
        self.strings.deinit(self.gpa);
        self.unique_identifier_counts.deinit(self.gpa);
    }
};
