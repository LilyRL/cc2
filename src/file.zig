const std = @import("std");
const lib = @import("root.zig");

const File = @This();

pub const FileId = struct {
    raw: u32,

    fn new(raw: u32) FileId {
        return .{ .raw = raw };
    }
};

source: []const u8,
path: []const u8,
// relative to cwd
name: []const u8,
linemap: std.ArrayList(usize),
id: FileId,

fn generateLinemap(source: []const u8, gpa: std.mem.Allocator) lib.AllocError!std.ArrayList(usize) {
    var linemap: std.ArrayList(usize) = .empty;
    try linemap.append(gpa, 0);

    for (source, 0..) |c, i| {
        if (c == '\n') {
            try linemap.append(gpa, i + 1);
        }
    }

    return linemap;
}

pub const Store = struct {
    id_to_file: IdToFileMap,
    path_to_id: PathToIdMap,
    gpa: std.mem.Allocator,

    const IdToFileMap = std.AutoHashMap(u64, File);
    const PathToIdMap = std.StringHashMap(FileId);

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .id_to_file = IdToFileMap.init(gpa), .path_to_id = PathToIdMap.init(gpa), .gpa = gpa };
    }

    pub fn newFile(self: *Store, path: []const u8, name: []const u8, source: []const u8) lib.AllocError!File {
        const id = self.id_to_file.count();
        const linemap = try generateLinemap(source, self.gpa);

        return .{
            .linemap = linemap,
            .source = source,
            .path = path,
            .name = name,
            .id = FileId.new(id),
        };
    }

    pub fn get(self: *const Store, id: FileId) ?File {
        return self.id_to_file.get(id.raw);
    }

    pub fn add(self: *Store, file: File) lib.AllocError!void {
        try self.path_to_id.put(file.path, file.id);
        try self.id_to_file.put(file.id.raw, file);
    }

    pub fn deinit(self: *Store) void {
        var iter = self.id_to_file.iterator();
        while (iter.next()) |i| {
            const value = i.value_ptr;
            value.linemap.deinit(self.gpa);
        }

        self.id_to_file.deinit();
        self.path_to_id.deinit();
    }
};
