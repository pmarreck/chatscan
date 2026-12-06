const std = @import("std");
const ParsedMessage = @import("parsed_message.zig").ParsedMessage;

const Identity = enum { user_item, user_client, agent_item };

pub const Seen = struct {
    ids: [@typeInfo(Identity).@"enum".fields.len]std.StringHashMapUnmanaged(void) = @splat(.empty),

    pub fn deinit(self: *Seen, allocator: std.mem.Allocator) void {
        for (&self.ids) |*map| {
            var keys = map.keyIterator();
            while (keys.next()) |key| allocator.free(key.*);
            map.deinit(allocator);
        }
    }

    fn remember(self: *Seen, allocator: std.mem.Allocator, kind: Identity, id: ?[]const u8) !bool {
        const key = id orelse return false;
        const map = &self.ids[@intFromEnum(kind)];
        if (map.contains(key)) return true;
        const owned = try allocator.dupe(u8, key);
        errdefer allocator.free(owned);
        try map.put(allocator, owned, {});
        return false;
    }
};

pub fn parseLine(allocator: std.mem.Allocator, line: []const u8, number: i64, project: []const u8) !?ParsedMessage {
    return parseVisibleLine(allocator, line, number, project, null);
}

pub fn parseVisibleLine(
    allocator: std.mem.Allocator,
    line: []const u8,
    number: i64,
    project: []const u8,
    seen: ?*Seen,
) !?ParsedMessage {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, line, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    defer parsed.deinit();

    const root = parsed.value;
    if (!is(field(root, "type"), "event_msg")) return null;
    const payload = field(root, "payload");
    const kind = field(payload, "type");
    var user: bool = undefined;
    var client_id: ?[]const u8 = null;
    var item_id: ?[]const u8 = null;
    const content = if (is(kind, "item_completed")) blk: {
        const item = field(payload, "item");
        const item_type = field(item, "type");
        user = is(item_type, "UserMessage");
        if (!user and !is(item_type, "AgentMessage")) return null;
        item_id = string(field(item, "id"));
        if (user) client_id = string(field(item, "client_id"));
        break :blk try visibleText(allocator, field(item, "content"));
    } else blk: {
        user = is(kind, "user_message");
        if (!user and !is(kind, "agent_message")) return null;
        if (user) {
            client_id = string(field(payload, "client_id"));
        } else {
            item_id = string(field(field(payload, "moderation"), "item_id"));
        }
        break :blk try allocator.dupe(u8, string(field(payload, "message")) orelse return null);
    };
    errdefer allocator.free(content);
    if (content.len == 0) {
        allocator.free(content);
        return null;
    }

    if (seen) |tracker| {
        const repeated_item = try tracker.remember(allocator, if (user) .user_item else .agent_item, item_id);
        const repeated_input = try tracker.remember(allocator, .user_client, client_id);
        if (repeated_item or repeated_input) {
            allocator.free(content);
            return null;
        }
    }

    const role = try allocator.dupe(u8, if (user) "user" else "assistant");
    errdefer allocator.free(role);
    const project_dir = try allocator.dupe(u8, project);
    errdefer allocator.free(project_dir);
    const timestamp = if (string(field(root, "timestamp"))) |value| try allocator.dupe(u8, value) else null;
    return .{
        .role = role,
        .content = content,
        .timestamp = timestamp,
        .project_dir = project_dir,
        .line_number = number,
    };
}

fn visibleText(allocator: std.mem.Allocator, value: std.json.Value) ![]u8 {
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);
    if (value == .array) for (value.array.items) |part| {
        const kind = field(part, "type");
        if (!is(kind, "text") and !is(kind, "Text")) continue;
        const text = string(field(part, "text")) orelse continue;
        try result.appendSlice(allocator, text);
    };
    return result.toOwnedSlice(allocator);
}

fn field(value: std.json.Value, key: []const u8) std.json.Value {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}

fn string(value: std.json.Value) ?[]const u8 {
    return if (value == .string and value.string.len != 0) value.string else null;
}

fn is(value: std.json.Value, expected: []const u8) bool {
    return std.mem.eql(u8, string(value) orelse return false, expected);
}
