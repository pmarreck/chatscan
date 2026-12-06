const std = @import("std");

pub const ParsedMessage = struct {
    role: []const u8,
    content: []const u8,
    timestamp: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
    project_name: ?[]const u8 = null,
    project_dir: ?[]const u8 = null,
    line_number: i64 = 0,

    pub fn deinit(self: *ParsedMessage, allocator: std.mem.Allocator) void {
        allocator.free(self.role);
        allocator.free(self.content);
        if (self.timestamp) |t| allocator.free(t);
        if (self.session_id) |s| allocator.free(s);
        if (self.project_name) |p| allocator.free(p);
        if (self.project_dir) |p| allocator.free(p);
    }
};
