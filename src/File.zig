const lib = @import("root.zig");
const std = @import("std");

const File = @This();

pub const FileId = struct {
    raw: usize,

    fn new(raw: usize) FileId {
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
    errdefer linemap.deinit(gpa);
    try linemap.append(gpa, 0);

    for (source, 0..) |c, i| {
        if (c == '\n') {
            try linemap.append(gpa, i + 1);
        }
    }

    return linemap;
}

pub const Store = struct {
    list: FileList,
    path_to_id: PathToIdMap,
    gpa: std.mem.Allocator,

    const FileList = std.ArrayList(File);
    const PathToIdMap = std.StringHashMap(FileId);

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .list = FileList.empty, .path_to_id = PathToIdMap.init(gpa), .gpa = gpa };
    }

    pub fn newFile(self: *Store, path: []const u8, name: []const u8, source: []const u8) lib.AllocError!*File {
        const id = self.list.items.len;
        const linemap = try generateLinemap(source, self.gpa);

        const file = File{
            .linemap = linemap,
            .source = source,
            .path = path,
            .name = name,
            .id = FileId.new(id),
        };

        try self.list.append(self.gpa, file);
        try self.path_to_id.put(file.path, file.id);
        return self.list.lastPtr().?;
    }

    pub fn get(self: *const Store, id: FileId) ?File {
        if (id.raw >= self.list.items.len) return null;

        return self.list.items[id.raw];
    }

    pub fn add(self: *Store, file: File) lib.AllocError!void {
        try self.path_to_id.put(file.path, file.id);
        try self.list.append(self.gpa, file);
    }

    pub fn deinit(self: *Store) void {
        for (self.list.items) |*file| {
            file.linemap.deinit(self.gpa);
        }

        self.list.deinit(self.gpa);
        self.path_to_id.deinit();
    }
};
