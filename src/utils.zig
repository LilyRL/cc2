const std = @import("std");

pub const TokenConsumer = @import("TokenConsumer.zig");

pub fn strcmp(a: []const u8, b: []const u8) bool {
    std.mem.eql(u8, a, b);
}

// like std.mem.eql, but calls .eql on T, rather than using the equality operator
pub fn customEql(T: type, a: []const T, b: []const T) bool {
    if (a.len != b.len) return false;
    if (a.len == 0) return true;
    if (@typeInfo(T) != .float and a.ptr == b.ptr) return true;

    for (a, b) |a_elem, b_elem| {
        if (!a_elem.eql(b_elem)) return false;
    }
    return true;
}

pub fn sliceContains(T: type, haystack: []const T, needle: T) bool {
    for (haystack) |thing| {
        if (thing == needle) {
            return true;
        }
    }
    return false;
}

pub fn bruteForceDuplicateCheck(T: type, haystack: []const T) bool {
    for (haystack, 0..) |thing, i| {
        for (haystack[i + 1 ..]) |other| {
            if (thing == other) {
                return true;
            }
        }
    }
    return false;
}

// returns the index of the last entry <= needle
pub fn binarySearch(items: []const usize, needle: usize) usize {
    if (items.len == 0) return 0;

    var min: usize = 0;
    var max: usize = items.len - 1;
    var result: usize = 0;

    while (min <= max) {
        const mid = min + (max - min) / 2;

        if (items[mid] <= needle) {
            result = mid;
            min = mid + 1;
        } else if (mid == 0) {
            break;
        } else {
            max = mid - 1;
        }
    }

    return result;
}

pub fn StaticArrayList(T: type, comptime n: usize) type {
    return struct {
        len: usize = 0,
        items: [n]T = undefined,

        const Self = @This();

        pub const empty = Self{};
        pub const capacity: usize = n;

        pub fn appendUnchecked(self: *Self, item: T) void {
            self.items[self.len] = item;
            self.len += 1;
        }

        pub fn append(self: *Self, item: T) error{Full}!void {
            if (self.len == n) {
                return error.Full;
            } else {
                self.items[self.len] = item;
                self.len += 1;
            }
        }
    };
}

pub fn ident(value: anytype) @TypeOf(value) {
    return value;
}

pub fn alignTo(n: anytype, to: @TypeOf(n)) @TypeOf(n) {
    const rem = n % to;
    if (rem == 0) {
        return n;
    } else {
        return n + (to - rem);
    }
}

pub fn new(alloc: std.mem.Allocator, v: anytype) std.mem.Allocator.Error!*@TypeOf(v) {
    const ptr = try alloc.create(@TypeOf(v));
    ptr.* = v;
    return ptr;
}
