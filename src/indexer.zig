const std = @import("std");
const storage = @import("storage.zig");
const conversation = @import("conversation.zig");
const embedding = @import("embedding.zig");
const config = @import("config.zig");
const runtime = @import("runtime.zig");
const grok = @import("grok.zig");
const codex = @import("codex.zig");

pub const IndexStats = struct {
    files_scanned: usize = 0,
    files_indexed: usize = 0,
    messages_indexed: usize = 0,
    embeddings_backfilled: usize = 0,
    files_deleted: usize = 0,
    embedding_failures: usize = 0,
};

pub fn indexAll(
    allocator: std.mem.Allocator,
    db: storage.Db,
    conversation_dir: []const u8,
    embedder: ?embedding.Embedder,
    batch_size: usize,
    force: bool,
    stderr: *std.Io.Writer,
) !IndexStats {
    return indexAllForLlm(allocator, db, conversation_dir, .claude, embedder, batch_size, force, stderr);
}

pub fn indexAllForLlm(
    allocator: std.mem.Allocator,
    db: storage.Db,
    conversation_dir: []const u8,
    llm: config.LlmSource,
    embedder: ?embedding.Embedder,
    batch_size: usize,
    force: bool,
    stderr: *std.Io.Writer,
) !IndexStats {
    if (llm == .grok) {
        return indexGrokSessions(allocator, db, conversation_dir, embedder, batch_size, force, stderr);
    }

    var stats = IndexStats{};

    // Find all conversation files
    const files = try conversation.findConversationFilesForLlm(allocator, conversation_dir, llm);
    defer {
        for (files) |f| allocator.free(f);
        allocator.free(files);
    }

    stats.files_scanned = files.len;

    if (files.len == 0) {
        _ = stderr.print("No conversation files found in {s}\n", .{conversation_dir}) catch {};
        _ = stderr.flush() catch {};
    } else {
        _ = stderr.print("Scanning {d} {s} conversation files...\n", .{ files.len, @tagName(llm) }) catch {};
        _ = stderr.flush() catch {};
    }

    // Get existing indexed files for incremental detection
    const indexed = try storage.getAllIndexedFiles(db, allocator);
    defer {
        for (indexed) |*item| {
            var m = item.*;
            m.deinit(allocator);
        }
        allocator.free(indexed);
    }

    // Build lookup set for indexed files
    var indexed_map = std.StringHashMap(storage.IndexedFile).init(allocator);
    defer indexed_map.deinit();
    for (indexed) |item| {
        try indexed_map.put(item.file_path, item);
    }

    // Track which files are still on disk (for deletion detection)
    var on_disk = std.StringHashMap(void).init(allocator);
    defer on_disk.deinit();

    // Embedding batch buffers
    var embed_texts = std.ArrayListUnmanaged([]const u8).empty;
    defer embed_texts.deinit(allocator);
    var embed_rowids = std.ArrayListUnmanaged(i64).empty;
    defer embed_rowids.deinit(allocator);

    if (embedder) |active_embedder| {
        const backfill = try backfillMissingEmbeddings(
            allocator,
            db,
            active_embedder,
            batch_size,
            stderr,
        );
        stats.embeddings_backfilled = backfill.indexed;
        stats.embedding_failures += backfill.failed;
        if (backfill.indexed > 0) {
            _ = stderr.print("  backfilled {d} missing embeddings\n", .{backfill.indexed}) catch {};
            _ = stderr.flush() catch {};
        }
    }

    // Ignore-pattern set: built-in defaults + colon-separated CHATSCAN_IGNORE
    // fragments. Matching files are skipped (never added to `on_disk`), so any
    // previously-indexed copy is purged by the deleted-files sweep below.
    const ignore_env = runtime.getEnvVarOwned(allocator, "CHATSCAN_IGNORE") catch null;
    defer if (ignore_env) |e| allocator.free(e);
    var ignore_patterns = std.ArrayListUnmanaged([]const u8).empty;
    defer ignore_patterns.deinit(allocator);
    for (config.default_ignore_patterns) |pat| try ignore_patterns.append(allocator, pat);
    if (ignore_env) |e| {
        var it = std.mem.tokenizeScalar(u8, e, ':');
        while (it.next()) |tok| try ignore_patterns.append(allocator, tok);
    }

    for (files) |file_path| {
        if (config.isIgnoredPath(file_path, ignore_patterns.items)) continue;
        try on_disk.put(file_path, {});

        // Get file mtime
        const file = std.Io.Dir.cwd().openFile(runtime.io(), file_path, .{}) catch continue;
        defer file.close(runtime.io());
        const stat = file.stat(runtime.io()) catch continue;
        const mtime: i64 = @intCast(if (llm == .codex)
            stat.mtime.nanoseconds
        else
            @divFloor(stat.mtime.nanoseconds, std.time.ns_per_s));

        // Check if file needs indexing
        var start_line: i64 = 0;
        const previous = indexed_map.get(file_path);
        const refresh_codex = llm == .codex and (force or
            (previous != null and previous.?.source == null));
        if (!force) {
            if (previous) |info| {
                if (info.source) |source| {
                    if (source != llm) continue;
                }
                if (!refresh_codex) {
                    if (info.mtime_ns == mtime and info.source != null) continue;
                    start_line = info.last_line;
                }
            }
        }

        // Read and parse the file
        const project_dir = conversation.extractProjectDir(file_path);

        const content = readFile(allocator, file_path) catch continue;
        defer allocator.free(content);

        // A migration should not discard rows if their old source ends early.
        if (refresh_codex and !force and previous.?.last_line > 0) {
            const lines = std.mem.count(u8, content, "\n") +
                @as(usize, @intFromBool(content.len > 0 and content[content.len - 1] != '\n'));
            if (lines < previous.?.last_line) continue;
        }
        const atomic_file = llm == .codex;
        if (atomic_file) try storage.beginTransaction(db);
        var committed = false;
        defer if (atomic_file and !committed) storage.rollbackTransaction(db);
        if (atomic_file) {
            var latest = try storage.getIndexedFile(db, allocator, file_path);
            defer if (latest) |*info| info.deinit(allocator);
            if (!sameCheckpoint(previous, latest)) continue;
        }
        if (refresh_codex) try storage.deleteMessagesByFile(db, file_path);

        var file_messages: usize = 0;
        var max_line: i64 = start_line;

        if (llm == .gemini) {
            // Gemini: JSON file with messages array
            const messages = conversation.parseGeminiFile(allocator, content, project_dir) catch continue;
            defer {
                for (messages) |*m| {
                    var msg = m.*;
                    msg.deinit(allocator);
                }
                allocator.free(messages);
            }

            for (messages) |msg| {
                const rowid = storage.insertMessage(db, .{
                    .file_path = file_path,
                    .line_number = msg.line_number,
                    .role = msg.role,
                    .content = msg.content,
                    .timestamp = msg.timestamp,
                    .session_id = msg.session_id,
                    .project_name = msg.project_name,
                    .project_dir = msg.project_dir,
                }) catch continue;

                if (embedder != null) {
                    const embed_text = if (msg.content.len > 1600)
                        try allocator.dupe(u8, msg.content[0..1600])
                    else
                        try allocator.dupe(u8, msg.content);
                    try embed_texts.append(allocator, embed_text);
                    try embed_rowids.append(allocator, rowid);

                    if (embed_texts.items.len >= batch_size) {
                        stats.embedding_failures += try flushEmbeddingBatch(allocator, db, embedder.?, &embed_texts, &embed_rowids);
                    }
                }

                file_messages += 1;
                max_line = @max(max_line, msg.line_number);
            }
        } else {
            // JSONL format (Claude or Codex)
            var line_number: i64 = 0;
            var line_iter = std.mem.splitScalar(u8, content, '\n');
            var seen: codex.Seen = .{};
            defer seen.deinit(allocator);

            while (line_iter.next()) |line| {
                line_number += 1;
                if (llm != .codex and line_number <= start_line) continue;
                if (line.len == 0) continue;

                var msg = (switch (llm) {
                    .claude => conversation.parseLine(allocator, line, line_number, project_dir) catch continue,
                    .codex => try codex.parseVisibleLine(allocator, line, line_number, project_dir, &seen),
                    .gemini, .grok, .all => unreachable,
                }) orelse continue;
                defer msg.deinit(allocator);
                if (line_number <= start_line) continue;

                // Insert into storage
                const rowid = storage.insertMessage(db, .{
                    .file_path = file_path,
                    .line_number = msg.line_number,
                    .role = msg.role,
                    .content = msg.content,
                    .timestamp = msg.timestamp,
                    .session_id = msg.session_id,
                    .project_name = msg.project_name,
                    .project_dir = msg.project_dir,
                }) catch |err| {
                    if (llm == .codex) return err;
                    continue;
                };

                // Queue for embedding
                if (embedder != null) {
                    const embed_text = if (msg.content.len > 1600)
                        try allocator.dupe(u8, msg.content[0..1600])
                    else
                        try allocator.dupe(u8, msg.content);
                    try embed_texts.append(allocator, embed_text);
                    try embed_rowids.append(allocator, rowid);

                    if (embed_texts.items.len >= batch_size) {
                        stats.embedding_failures += try flushEmbeddingBatch(allocator, db, embedder.?, &embed_texts, &embed_rowids);
                    }
                }

                file_messages += 1;
                max_line = @max(max_line, line_number);
            }
        }

        try storage.upsertIndexedSource(db, file_path, mtime, max_line, llm);
        if (atomic_file) {
            try storage.commitTransaction(db);
            committed = true;
        }
        if (file_messages > 0) {
            stats.files_indexed += 1;
            stats.messages_indexed += file_messages;
        }

        // Progress
        if (stats.files_indexed > 0 and stats.files_indexed % 50 == 0) {
            _ = stderr.print("  indexed {d} files, {d} messages...\n", .{ stats.files_indexed, stats.messages_indexed }) catch {};
            _ = stderr.flush() catch {};
        }
    }

    // Flush remaining embeddings
    if (embedder != null and embed_texts.items.len > 0) {
        stats.embedding_failures += try flushEmbeddingBatch(allocator, db, embedder.?, &embed_texts, &embed_rowids);
    }

    // Detect deleted files
    for (indexed) |item| {
        if ((item.source == null or item.source == llm) and
            pathIsWithinRoot(item.file_path, conversation_dir) and !on_disk.contains(item.file_path))
        {
            storage.deleteMessagesByFile(db, item.file_path) catch |err| {
                _ = stderr.print("warning: could not remove stale messages for {s}: {s}\n", .{ item.file_path, @errorName(err) }) catch {};
                _ = stderr.flush() catch {};
                continue;
            };
            storage.deleteIndexedFile(db, item.file_path) catch |err| {
                _ = stderr.print("warning: could not remove stale index entry for {s}: {s}\n", .{ item.file_path, @errorName(err) }) catch {};
                _ = stderr.flush() catch {};
                continue;
            };
            stats.files_deleted += 1;
        }
    }

    _ = stderr.print("Done: {d} files indexed, {d} messages, {d} files removed\n", .{
        stats.files_indexed, stats.messages_indexed, stats.files_deleted,
    }) catch {};
    if (stats.embedding_failures > 0) {
        _ = stderr.print("Warning: {d} embeddings failed to index; semantic search may miss these messages (keyword search unaffected)\n", .{stats.embedding_failures}) catch {};
    }
    _ = stderr.flush() catch {};

    return stats;
}

fn sameCheckpoint(previous: ?storage.IndexedFile, latest: ?storage.IndexedFile) bool {
    const old = previous orelse return latest == null;
    const current = latest orelse return false;
    return old.mtime_ns == current.mtime_ns and old.last_line == current.last_line and
        old.source == current.source;
}

fn indexGrokSessions(
    allocator: std.mem.Allocator,
    db: storage.Db,
    sessions_root: []const u8,
    embedder: ?embedding.Embedder,
    batch_size: usize,
    force: bool,
    stderr: *std.Io.Writer,
) !IndexStats {
    var stats = IndexStats{};
    const sessions = try grok.findSessions(allocator, sessions_root);
    defer {
        for (sessions) |*session| session.deinit(allocator);
        allocator.free(sessions);
    }
    stats.files_scanned = sessions.len;

    if (grok.findDuplicateSession(sessions)) |duplicate| {
        _ = stderr.print(
            "error: duplicate Grok session id '{s}' in:\n  {s}\n  {s}\n",
            .{ duplicate.id, duplicate.first_summary_path, duplicate.second_summary_path },
        ) catch {};
        _ = stderr.flush() catch {};
        return error.DuplicateGrokSessionId;
    }

    const indexed = try storage.getAllIndexedFiles(db, allocator);
    defer {
        for (indexed) |*item| item.deinit(allocator);
        allocator.free(indexed);
    }
    var indexed_map = std.StringHashMap(storage.IndexedFile).init(allocator);
    defer indexed_map.deinit();
    for (indexed) |item| try indexed_map.put(item.file_path, item);

    var on_disk = std.StringHashMap(void).init(allocator);
    defer on_disk.deinit();

    if (embedder) |active_embedder| {
        const backfill = try backfillMissingEmbeddings(allocator, db, active_embedder, batch_size, stderr);
        stats.embeddings_backfilled = backfill.indexed;
        stats.embedding_failures += backfill.failed;
    }

    if (sessions.len == 0) {
        _ = stderr.print("No Grok sessions found in {s}\n", .{sessions_root}) catch {};
    } else {
        _ = stderr.print("Scanning {d} grok conversation files...\n", .{sessions.len}) catch {};
    }
    _ = stderr.flush() catch {};

    for (sessions) |session| {
        const file = std.Io.Dir.cwd().openFile(runtime.io(), session.updates_path, .{}) catch continue;
        defer file.close(runtime.io());
        const stat = file.stat(runtime.io()) catch continue;
        try on_disk.put(session.updates_path, {});
        const checkpoint = grokFileCheckpoint(stat, session.id, session.cwd);

        const prior = indexed_map.get(session.updates_path);
        if (!force) {
            if (prior) |info| {
                if (info.source != null and info.source != .grok) continue;
                if (info.mtime_ns == checkpoint) {
                    if (info.source == null)
                        try storage.upsertIndexedSource(db, session.updates_path, checkpoint, info.last_line, .grok);
                    continue;
                }
            }
        }

        const content = readFile(allocator, session.updates_path) catch continue;
        defer allocator.free(content);
        const last_complete_line = grok.lastCompleteRecordLine(allocator, content);
        if (!force) {
            if (prior) |info| {
                if (last_complete_line < info.last_line) {
                    _ = stderr.print(
                        "warning: Grok source appears truncated; preserving indexed rows for {s}\n",
                        .{session.updates_path},
                    ) catch {};
                    continue;
                }
            }
        }

        const messages = try grok.parseUpdates(allocator, content, session.id, session.cwd);
        defer {
            for (messages) |*message| message.deinit(allocator);
            allocator.free(messages);
        }

        var embed_texts = std.ArrayListUnmanaged([]const u8).empty;
        defer {
            for (embed_texts.items) |text| allocator.free(text);
            embed_texts.deinit(allocator);
        }
        var embed_rowids = std.ArrayListUnmanaged(i64).empty;
        defer embed_rowids.deinit(allocator);

        try storage.beginTransaction(db);
        var committed = false;
        defer if (!committed) storage.rollbackTransaction(db);
        try storage.deleteMessagesByFile(db, session.updates_path);
        for (messages) |message| {
            const rowid = try storage.insertMessage(db, .{
                .file_path = session.updates_path,
                .line_number = message.line_number,
                .role = message.role,
                .content = message.content,
                .timestamp = message.timestamp,
                .session_id = message.session_id,
                .project_name = message.project_name,
                .project_dir = message.project_dir,
            });
            if (embedder != null) {
                const text = message.content[0..@min(message.content.len, 1600)];
                try embed_texts.append(allocator, try allocator.dupe(u8, text));
                try embed_rowids.append(allocator, rowid);
                if (embed_texts.items.len >= @max(batch_size, 1)) {
                    stats.embedding_failures += try flushEmbeddingBatch(
                        allocator,
                        db,
                        embedder.?,
                        &embed_texts,
                        &embed_rowids,
                    );
                }
            }
        }
        if (embedder != null and embed_texts.items.len > 0) {
            stats.embedding_failures += try flushEmbeddingBatch(
                allocator,
                db,
                embedder.?,
                &embed_texts,
                &embed_rowids,
            );
        }
        try storage.upsertIndexedSource(db, session.updates_path, checkpoint, last_complete_line, .grok);
        try storage.commitTransaction(db);
        committed = true;

        if (messages.len > 0) {
            stats.files_indexed += 1;
            stats.messages_indexed += messages.len;
        }
    }

    for (indexed) |item| {
        if ((item.source == null or item.source == .grok) and
            pathIsWithinRoot(item.file_path, sessions_root) and !on_disk.contains(item.file_path))
        {
            try storage.beginTransaction(db);
            var committed = false;
            defer if (!committed) storage.rollbackTransaction(db);
            try storage.deleteMessagesByFile(db, item.file_path);
            try storage.deleteIndexedFile(db, item.file_path);
            try storage.commitTransaction(db);
            committed = true;
            stats.files_deleted += 1;
        }
    }

    _ = stderr.print("Done: {d} files indexed, {d} messages, {d} files removed\n", .{
        stats.files_indexed,
        stats.messages_indexed,
        stats.files_deleted,
    }) catch {};
    _ = stderr.flush() catch {};
    return stats;
}

fn grokFileCheckpoint(stat: std.Io.File.Stat, session_id: []const u8, cwd: []const u8) i64 {
    const modified: i64 = @intCast(stat.mtime.nanoseconds);
    const size: i64 = @intCast(stat.size);
    var hash = std.hash.Wyhash.init(0);
    hash.update(std.mem.asBytes(&modified));
    hash.update(std.mem.asBytes(&size));
    hash.update(session_id);
    hash.update(cwd);
    return @bitCast(hash.final());
}

/// Classify a stored file under one source root without matching sibling prefixes.
fn pathIsWithinRoot(path: []const u8, root: []const u8) bool {
    if (root.len == 0 or isFilesystemRoot(root) or path.len < root.len) return false;
    if (!std.mem.startsWith(u8, path, root)) return false;
    if (path.len == root.len) return true;
    if (isPathSeparator(root[root.len - 1])) return true;
    return isPathSeparator(path[root.len]);
}

fn isPathSeparator(byte: u8) bool {
    return byte == '/' or byte == '\\';
}

fn isFilesystemRoot(path: []const u8) bool {
    var only_separators = true;
    for (path) |byte| only_separators = only_separators and isPathSeparator(byte);
    if (only_separators) return true;
    return path.len == 3 and std.ascii.isAlphabetic(path[0]) and
        path[1] == ':' and isPathSeparator(path[2]);
}

test "source-root ownership classifies path sets without broad or sibling matches" {
    const cases = [_]struct { path: []const u8, root: []const u8, expected: bool }{
        .{ .path = "/home/p/.claude/projects/a/log.jsonl", .root = "/home/p/.claude/projects", .expected = true },
        .{ .path = "/home/p/.claude/projects/a/log.jsonl", .root = "/home/p/.claude/projects/", .expected = true },
        .{ .path = "/home/p/.claude/projects-copy/a/log.jsonl", .root = "/home/p/.claude/projects", .expected = false },
        .{ .path = "/home/p/.codex/sessions/log.jsonl", .root = "/home/p/.claude/projects", .expected = false },
        .{ .path = "/home/p/.claude/projects/a/log.jsonl", .root = "/", .expected = false },
        .{ .path = "C:\\Users\\p\\.claude\\projects\\a\\log.jsonl", .root = "C:\\Users\\p\\.claude\\projects", .expected = true },
        .{ .path = "C:\\Users\\p\\.claude\\projects-copy\\a\\log.jsonl", .root = "C:\\Users\\p\\.claude\\projects", .expected = false },
        .{ .path = "C:\\Users\\p\\.claude\\projects\\a\\log.jsonl", .root = "C:\\", .expected = false },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.expected, pathIsWithinRoot(case.path, case.root));
    }
}

const BackfillStats = struct {
    indexed: usize = 0,
    failed: usize = 0,
};

fn renderBackfillProgress(buffer: []u8, stats: BackfillStats) ![]u8 {
    return std.fmt.bufPrint(
        buffer,
        "  embedding repair: {d} processed ({d} stored, {d} failed)\n",
        .{ stats.indexed + stats.failed, stats.indexed, stats.failed },
    );
}

/// Repair lexical-only rows without reparsing unchanged conversation files by
/// walking missing database rowids in bounded batches.
fn backfillMissingEmbeddings(
    allocator: std.mem.Allocator,
    db: storage.Db,
    embedder: embedding.Embedder,
    configured_batch_size: usize,
    stderr: *std.Io.Writer,
) !BackfillStats {
    const progress_interval: usize = 1000;
    const batch_size = @max(configured_batch_size, 1);
    var stats = BackfillStats{};
    var after_rowid: i64 = 0;
    var next_progress: usize = progress_interval;
    var texts = std.ArrayListUnmanaged([]const u8).empty;
    defer {
        for (texts.items) |text| allocator.free(text);
        texts.deinit(allocator);
    }
    var rowids = std.ArrayListUnmanaged(i64).empty;
    defer rowids.deinit(allocator);

    while (true) {
        const pending = try storage.getMessagesMissingEmbeddings(
            db,
            allocator,
            after_rowid,
            batch_size,
        );
        defer {
            for (pending) |*item| item.deinit(allocator);
            allocator.free(pending);
        }
        if (pending.len == 0) break;

        for (pending) |item| {
            after_rowid = item.rowid;
            const content = item.content[0..@min(item.content.len, 1600)];
            const owned_content = try allocator.dupe(u8, content);
            texts.append(allocator, owned_content) catch |err| {
                allocator.free(owned_content);
                return err;
            };
            try rowids.append(allocator, item.rowid);
        }

        const attempted = rowids.items.len;
        const failed = try flushEmbeddingBatch(allocator, db, embedder, &texts, &rowids);
        stats.indexed += attempted - failed;
        stats.failed += failed;

        const processed = stats.indexed + stats.failed;
        if (processed >= next_progress) {
            var progress_buffer: [128]u8 = undefined;
            const progress = try renderBackfillProgress(&progress_buffer, stats);
            _ = stderr.writeAll(progress) catch {};
            _ = stderr.flush() catch {};
            next_progress = (processed / progress_interval + 1) * progress_interval;
        }
    }

    return stats;
}

fn flushEmbeddingBatch(
    allocator: std.mem.Allocator,
    db: storage.Db,
    embedder: embedding.Embedder,
    texts: *std.ArrayListUnmanaged([]const u8),
    rowids: *std.ArrayListUnmanaged(i64),
) !usize {
    if (texts.items.len == 0) return 0;

    // Number of inputs that ended up with no stored embedding (failed embed or insert).
    var failures: usize = 0;

    const embeddings = embedder.embed(embedder.ctx, allocator, texts.items) catch {
        // Batch failed (e.g. one input exceeds context length) — retry individually
        for (texts.items, 0..) |text, idx| {
            const single = [_][]const u8{text};
            const single_emb = embedder.embed(embedder.ctx, allocator, &single) catch {
                failures += 1; // Skip this input
                continue;
            };
            defer embedder.free(embedder.ctx, allocator, single_emb);
            if (single_emb.len > 0) {
                storage.insertEmbedding(db, allocator, rowids.items[idx], single_emb[0]) catch {
                    failures += 1;
                };
            } else {
                failures += 1;
            }
        }
        for (texts.items) |t| allocator.free(t);
        texts.clearRetainingCapacity();
        rowids.clearRetainingCapacity();
        return failures;
    };
    defer embedder.free(embedder.ctx, allocator, embeddings);

    for (embeddings, 0..) |vec, idx| {
        storage.insertEmbedding(db, allocator, rowids.items[idx], vec) catch {
            failures += 1;
        };
    }
    // If the provider returned fewer vectors than inputs, the tail rows got nothing.
    if (embeddings.len < rowids.items.len) failures += rowids.items.len - embeddings.len;

    for (texts.items) |t| allocator.free(t);
    texts.clearRetainingCapacity();
    rowids.clearRetainingCapacity();
    return failures;
}

fn readFile(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const file = try std.Io.Dir.cwd().openFile(runtime.io(), path, .{});
    defer file.close(runtime.io());
    const stat = try file.stat(runtime.io());
    if (stat.size > 100 * 1024 * 1024) return error.FileTooLarge; // 100MB cap
    return runtime.readToEndAlloc(file, allocator, 100 * 1024 * 1024);
}

test "indexAll with empty dir" {
    const allocator = std.testing.allocator;
    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);

    var result = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer result.deinit(allocator);

    var buf: [256]u8 = undefined;
    var w = std.Io.File.stderr().writer(runtime.io(), &buf);

    const stats = try indexAll(allocator, db, "/tmp/nonexistent-chatscan-test-dir", null, 16, false, &w.interface);
    try std.testing.expectEqual(@as(usize, 0), stats.files_scanned);
}

// An embedder that always fails, to exercise the embedding-failure accounting path.
const AlwaysFailEmbedder = struct {
    fn embed(ctx: *anyopaque, allocator: std.mem.Allocator, inputs: []const []const u8) anyerror![][]f32 {
        _ = ctx;
        _ = allocator;
        _ = inputs;
        return error.EmbedUnavailable;
    }
    fn free(ctx: *anyopaque, allocator: std.mem.Allocator, embeddings: [][]f32) void {
        _ = ctx;
        _ = allocator;
        _ = embeddings;
    }
};

test "indexAll counts embedding failures without losing FTS indexing" {
    const allocator = std.testing.allocator;

    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);

    const conv_dir = try std.fmt.allocPrint(allocator, "{s}/chatscan-idx-embedfail", .{tmpdir});
    defer allocator.free(conv_dir);
    const proj_dir = try std.fmt.allocPrint(allocator, "{s}/-Users-test-proj", .{conv_dir});
    defer allocator.free(proj_dir);
    const file_path = try std.fmt.allocPrint(allocator, "{s}/session.jsonl", .{proj_dir});
    defer allocator.free(file_path);

    std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    std.Io.Dir.cwd().createDirPath(runtime.io(), proj_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    {
        const f = try std.Io.Dir.cwd().createFile(runtime.io(), file_path, .{});
        defer f.close(runtime.io());
        try f.writeStreamingAll(runtime.io(),
            \\{"type":"user","timestamp":"2026-03-06T12:00:00Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"hello world"}]}}
            \\{"type":"user","timestamp":"2026-03-06T12:00:01Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"second message"}]}}
            \\
        );
    }

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var result = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer result.deinit(allocator);

    var dummy: u8 = 0;
    const embedder = embedding.Embedder{
        .ctx = @ptrCast(&dummy),
        .embed = AlwaysFailEmbedder.embed,
        .free = AlwaysFailEmbedder.free,
    };

    var buf: [256]u8 = undefined;
    var w = std.Io.File.stderr().writer(runtime.io(), &buf);

    const stats = try indexAll(allocator, db, conv_dir, embedder, 16, false, &w.interface);
    // Both messages are still indexed for keyword search...
    try std.testing.expectEqual(@as(usize, 2), stats.messages_indexed);
    // ...but every embedding failed, and the user is told so via the counter.
    try std.testing.expectEqual(@as(usize, 2), stats.embedding_failures);
}

// An embedder that returns correctly-sized vectors, to exercise the success path.
const OkEmbedder = struct {
    fn embed(ctx: *anyopaque, allocator: std.mem.Allocator, inputs: []const []const u8) anyerror![][]f32 {
        _ = ctx;
        const out = try allocator.alloc([]f32, inputs.len);
        errdefer allocator.free(out);
        for (out) |*v| {
            v.* = try allocator.alloc(f32, 1024);
            @memset(v.*, 0);
            v.*[0] = 0.1;
        }
        return out;
    }
    fn free(ctx: *anyopaque, allocator: std.mem.Allocator, embeddings: [][]f32) void {
        _ = ctx;
        for (embeddings) |v| allocator.free(v);
        allocator.free(embeddings);
    }
};

fn testEmbeddingCount(db: storage.Db) i64 {
    const c = storage.sqlite;
    const sql = "SELECT COUNT(*) FROM embeddings";
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return -1;
    defer _ = c.sqlite3_finalize(stmt);
    if (c.sqlite3_step(stmt.?) != c.SQLITE_ROW) return -1;
    return c.sqlite3_column_int64(stmt.?, 0);
}

fn testFtsCount(db: storage.Db) i64 {
    const c = storage.sqlite;
    const sql = "SELECT COUNT(*) FROM messages_fts";
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return -1;
    defer _ = c.sqlite3_finalize(stmt);
    if (c.sqlite3_step(stmt.?) != c.SQLITE_ROW) return -1;
    return c.sqlite3_column_int64(stmt.?, 0);
}

test "empty-source sweep expires only records inside the active source root" {
    const allocator = std.testing.allocator;
    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);

    const claude_root = try std.fmt.allocPrint(allocator, "{s}/chatscan-test-stale-sweep/claude", .{tmpdir});
    defer allocator.free(claude_root);
    const stale_file = try std.fmt.allocPrint(allocator, "{s}/stale-project/stale.jsonl", .{claude_root});
    defer allocator.free(stale_file);
    const foreign_file = try std.fmt.allocPrint(allocator, "{s}/chatscan-test-stale-sweep/codex/2026/08/05/live.jsonl", .{tmpdir});
    defer allocator.free(foreign_file);
    const sibling_file = try std.fmt.allocPrint(allocator, "{s}/chatscan-test-stale-sweep/claude-copy/live.jsonl", .{tmpdir});
    defer allocator.free(sibling_file);

    const test_root = std.fs.path.dirname(claude_root).?;
    std.Io.Dir.cwd().deleteTree(runtime.io(), test_root) catch {};
    try std.Io.Dir.cwd().createDirPath(runtime.io(), claude_root);
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), test_root) catch {};

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var schema = try storage.initSchema(allocator, db, .{ .embedding_dim = 2 });
    defer schema.deinit(allocator);

    const stale_rowid = try storage.insertMessage(db, .{
        .file_path = stale_file,
        .line_number = 1,
        .role = "user",
        .content = "stale claude message",
    });
    const foreign_rowid = try storage.insertMessage(db, .{
        .file_path = foreign_file,
        .line_number = 1,
        .role = "user",
        .content = "live codex message",
    });
    const sibling_rowid = try storage.insertMessage(db, .{
        .file_path = sibling_file,
        .line_number = 1,
        .role = "user",
        .content = "live sibling message",
    });
    try storage.insertEmbedding(db, allocator, stale_rowid, &.{ 0.1, 0.2 });
    try storage.insertEmbedding(db, allocator, foreign_rowid, &.{ 0.3, 0.4 });
    try storage.insertEmbedding(db, allocator, sibling_rowid, &.{ 0.5, 0.6 });
    try storage.upsertIndexedFile(db, stale_file, 1, 1);
    try storage.upsertIndexedFile(db, foreign_file, 1, 1);
    try storage.upsertIndexedFile(db, sibling_file, 1, 1);

    var output_buffer: [512]u8 = undefined;
    var output = std.Io.Writer.fixed(&output_buffer);
    const stats = try indexAllForLlm(allocator, db, claude_root, .claude, null, 16, false, &output);

    try std.testing.expectEqual(@as(usize, 1), stats.files_deleted);
    try std.testing.expectEqual(@as(i64, 2), storage.getMessageCount(db));
    try std.testing.expectEqual(@as(i64, 2), testFtsCount(db));
    try std.testing.expectEqual(@as(i64, 2), testEmbeddingCount(db));

    var stale = try storage.getIndexedFile(db, allocator, stale_file);
    if (stale) |*item| item.deinit(allocator);
    try std.testing.expect(stale == null);
    var foreign = try storage.getIndexedFile(db, allocator, foreign_file);
    defer if (foreign) |*item| item.deinit(allocator);
    try std.testing.expect(foreign != null);
    var sibling = try storage.getIndexedFile(db, allocator, sibling_file);
    defer if (sibling) |*item| item.deinit(allocator);
    try std.testing.expect(sibling != null);
}

test "renderBackfillProgress reports processed succeeded and failed counts" {
    var buffer: [128]u8 = undefined;
    const rendered = try renderBackfillProgress(&buffer, .{
        .indexed = 992,
        .failed = 8,
    });
    try std.testing.expectEqualStrings(
        "  embedding repair: 1000 processed (992 stored, 8 failed)\n",
        rendered,
    );
}

test "indexAll backfills embeddings for unchanged lexical-only messages" {
    const allocator = std.testing.allocator;

    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);

    const conv_dir = try std.fmt.allocPrint(allocator, "{s}/chatscan-idx-backfill", .{tmpdir});
    defer allocator.free(conv_dir);
    const proj_dir = try std.fmt.allocPrint(allocator, "{s}/-Users-test-proj", .{conv_dir});
    defer allocator.free(proj_dir);
    const file_path = try std.fmt.allocPrint(allocator, "{s}/session.jsonl", .{proj_dir});
    defer allocator.free(file_path);

    std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    std.Io.Dir.cwd().createDirPath(runtime.io(), proj_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    {
        const f = try std.Io.Dir.cwd().createFile(runtime.io(), file_path, .{});
        defer f.close(runtime.io());
        try f.writeStreamingAll(runtime.io(),
            \\{"type":"user","timestamp":"2026-03-06T12:00:00Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"first lexical-only message"}]}}
            \\{"type":"user","timestamp":"2026-03-06T12:00:01Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"second lexical-only message"}]}}
            \\
        );
    }

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var result = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer result.deinit(allocator);

    var buf: [256]u8 = undefined;
    var w = std.Io.File.stderr().writer(runtime.io(), &buf);

    const lexical_stats = try indexAll(allocator, db, conv_dir, null, 16, false, &w.interface);
    try std.testing.expectEqual(@as(usize, 2), lexical_stats.messages_indexed);
    try std.testing.expectEqual(@as(i64, 0), testEmbeddingCount(db));

    var dummy: u8 = 0;
    const embedder = embedding.Embedder{
        .ctx = @ptrCast(&dummy),
        .embed = OkEmbedder.embed,
        .free = OkEmbedder.free,
    };
    const backfill_stats = try indexAll(allocator, db, conv_dir, embedder, 16, false, &w.interface);
    try std.testing.expectEqual(@as(usize, 0), backfill_stats.messages_indexed);
    try std.testing.expectEqual(@as(usize, 2), backfill_stats.embeddings_backfilled);
    try std.testing.expectEqual(@as(i64, 2), testEmbeddingCount(db));
}

test "indexAll indexes files across batch boundary and skips unchanged on reindex" {
    const allocator = std.testing.allocator;

    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);

    const conv_dir = try std.fmt.allocPrint(allocator, "{s}/chatscan-idx-success", .{tmpdir});
    defer allocator.free(conv_dir);
    const proj_dir = try std.fmt.allocPrint(allocator, "{s}/-Users-test-proj", .{conv_dir});
    defer allocator.free(proj_dir);
    const file_path = try std.fmt.allocPrint(allocator, "{s}/session.jsonl", .{proj_dir});
    defer allocator.free(file_path);

    std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    std.Io.Dir.cwd().createDirPath(runtime.io(), proj_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    {
        const f = try std.Io.Dir.cwd().createFile(runtime.io(), file_path, .{});
        defer f.close(runtime.io());
        try f.writeStreamingAll(runtime.io(),
            \\{"type":"user","timestamp":"2026-03-06T12:00:00Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"hello world"}]}}
            \\{"type":"user","timestamp":"2026-03-06T12:00:01Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"second message"}]}}
            \\
        );
    }

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var result = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer result.deinit(allocator);

    var dummy: u8 = 0;
    const embedder = embedding.Embedder{
        .ctx = @ptrCast(&dummy),
        .embed = OkEmbedder.embed,
        .free = OkEmbedder.free,
    };

    var buf: [256]u8 = undefined;
    var w = std.Io.File.stderr().writer(runtime.io(), &buf);

    // batch_size of 1 forces a flush after every message — exercises the flush boundary.
    const stats = try indexAll(allocator, db, conv_dir, embedder, 1, false, &w.interface);
    try std.testing.expectEqual(@as(usize, 1), stats.files_scanned);
    try std.testing.expectEqual(@as(usize, 1), stats.files_indexed);
    try std.testing.expectEqual(@as(usize, 2), stats.messages_indexed);
    try std.testing.expectEqual(@as(usize, 0), stats.embedding_failures);
    try std.testing.expectEqual(@as(i64, 2), storage.getMessageCount(db));

    // Reindex with the file unchanged: it should be scanned but not re-indexed.
    const stats2 = try indexAll(allocator, db, conv_dir, embedder, 1, false, &w.interface);
    try std.testing.expectEqual(@as(usize, 1), stats2.files_scanned);
    try std.testing.expectEqual(@as(usize, 0), stats2.files_indexed);
    try std.testing.expectEqual(@as(usize, 0), stats2.messages_indexed);
}

test "indexAll skips claude-mem observer sessions by default" {
    const allocator = std.testing.allocator;
    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);

    const conv_dir = try std.fmt.allocPrint(allocator, "{s}/chatscan-idx-ignore", .{tmpdir});
    defer allocator.free(conv_dir);
    const good_dir = try std.fmt.allocPrint(allocator, "{s}/-home-x-Code-realproj", .{conv_dir});
    defer allocator.free(good_dir);
    const obs_dir = try std.fmt.allocPrint(allocator, "{s}/-home-x--claude-mem-observer-sessions", .{conv_dir});
    defer allocator.free(obs_dir);
    const good_file = try std.fmt.allocPrint(allocator, "{s}/s.jsonl", .{good_dir});
    defer allocator.free(good_file);
    const obs_file = try std.fmt.allocPrint(allocator, "{s}/s.jsonl", .{obs_dir});
    defer allocator.free(obs_file);

    std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    std.Io.Dir.cwd().createDirPath(runtime.io(), good_dir) catch {};
    std.Io.Dir.cwd().createDirPath(runtime.io(), obs_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    const line =
        \\{"type":"user","timestamp":"2026-03-06T12:00:00Z","sessionId":"s1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"widget content here"}]}}
    ;
    {
        const f = try std.Io.Dir.cwd().createFile(runtime.io(), good_file, .{});
        defer f.close(runtime.io());
        try f.writeStreamingAll(runtime.io(), line);
    }
    {
        const f = try std.Io.Dir.cwd().createFile(runtime.io(), obs_file, .{});
        defer f.close(runtime.io());
        try f.writeStreamingAll(runtime.io(), line);
    }

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var result = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer result.deinit(allocator);

    var buf: [256]u8 = undefined;
    var w = std.Io.File.stderr().writer(runtime.io(), &buf);
    const stats = try indexAll(allocator, db, conv_dir, null, 16, false, &w.interface);

    // Two files on disk, but the observer dir is skipped -> only one indexed.
    try std.testing.expectEqual(@as(usize, 2), stats.files_scanned);
    try std.testing.expectEqual(@as(usize, 1), stats.files_indexed);
}

test "indexAll purges a previously-indexed observer file (existing index cleanup)" {
    const allocator = std.testing.allocator;
    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);

    const conv_dir = try std.fmt.allocPrint(allocator, "{s}/chatscan-idx-purge", .{tmpdir});
    defer allocator.free(conv_dir);
    const obs_dir = try std.fmt.allocPrint(allocator, "{s}/-home-x--claude-mem-observer-sessions", .{conv_dir});
    defer allocator.free(obs_dir);
    const obs_file = try std.fmt.allocPrint(allocator, "{s}/s.jsonl", .{obs_dir});
    defer allocator.free(obs_file);

    std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    std.Io.Dir.cwd().createDirPath(runtime.io(), obs_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), conv_dir) catch {};
    { // observer file still on disk (so it's scanned, then skipped by the ignore)
        const f = try std.Io.Dir.cwd().createFile(runtime.io(), obs_file, .{});
        defer f.close(runtime.io());
        try f.writeStreamingAll(runtime.io(),
            \\{"type":"user","timestamp":"2026-03-06T12:00:00Z","sessionId":"o1","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"obs xml here"}]}}
        );
    }

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var result = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer result.deinit(allocator);

    // Simulate a pre-ignore index entry for the observer file.
    _ = try storage.insertMessage(db, .{
        .file_path = obs_file,
        .line_number = 1,
        .role = "user",
        .content = "obs xml here",
        .timestamp = null,
        .session_id = "o1",
        .project_name = "obs",
        .project_dir = "-home-x--claude-mem-observer-sessions",
    });
    try storage.upsertIndexedFile(db, obs_file, 111, 1);
    {
        var pre = try storage.getIndexedFile(db, allocator, obs_file);
        try std.testing.expect(pre != null);
        if (pre) |*m| m.deinit(allocator);
    }

    var buf: [256]u8 = undefined;
    var w = std.Io.File.stderr().writer(runtime.io(), &buf);
    const stats = try indexAll(allocator, db, conv_dir, null, 16, false, &w.interface);

    // The observer file is on disk but ignored -> its stale index rows are purged.
    try std.testing.expect(stats.files_deleted >= 1);
    var maybe = try storage.getIndexedFile(db, allocator, obs_file);
    if (maybe) |*m| m.deinit(allocator);
    try std.testing.expect(maybe == null);
}

fn writeGrokIndexFixture(path: []const u8, content: []const u8) !void {
    const parent = std.fs.path.dirname(path) orelse return error.InvalidPath;
    try std.Io.Dir.cwd().createDirPath(runtime.io(), parent);
    const file = try std.Io.Dir.cwd().createFile(runtime.io(), path, .{});
    defer file.close(runtime.io());
    try file.writeStreamingAll(runtime.io(), content);
}

test "Grok indexing is idempotent, appends once, and preserves rows across truncation" {
    const allocator = std.testing.allocator;
    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);
    var namespace: u8 = 0;
    const root = try std.fmt.allocPrint(allocator, "{s}/chatscan-grok-index-{x}", .{ tmpdir, @intFromPtr(&namespace) });
    defer allocator.free(root);
    std.Io.Dir.cwd().deleteTree(runtime.io(), root) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), root) catch {};

    const summary_path = try std.fmt.allocPrint(allocator, "{s}/group-a/session-a/summary.json", .{root});
    defer allocator.free(summary_path);
    const updates_path = try std.fmt.allocPrint(allocator, "{s}/group-a/session-a/updates.jsonl", .{root});
    defer allocator.free(updates_path);
    try writeGrokIndexFixture(summary_path, "{\"info\":{\"id\":\"session-a\",\"cwd\":\"/workspace/alpha\"}}\n");
    const initial_updates =
        \\{"method":"session/update","timestamp":"2026-09-02T12:00:00Z","params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"First"}}}}
        \\{"method":"session/update","params":{"update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"noise"}}}}
        \\{"method":"session/update","timestamp":"2026-09-02T12:00:01Z","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Answer"}}}}
        \\
    ;
    try writeGrokIndexFixture(updates_path, initial_updates);

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var schema = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer schema.deinit(allocator);
    var output_buffer: [4096]u8 = undefined;
    var output = std.Io.Writer.fixed(&output_buffer);

    const first = try indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output);
    try std.testing.expectEqual(@as(usize, 1), first.files_scanned);
    try std.testing.expectEqual(@as(usize, 1), first.files_indexed);
    try std.testing.expectEqual(@as(usize, 2), first.messages_indexed);
    try std.testing.expectEqual(@as(i64, 2), storage.getMessageCount(db));

    const unchanged = try indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output);
    try std.testing.expectEqual(@as(usize, 0), unchanged.files_indexed);
    try std.testing.expectEqual(@as(usize, 0), unchanged.messages_indexed);
    try std.testing.expectEqual(@as(i64, 2), storage.getMessageCount(db));

    try writeGrokIndexFixture(summary_path, "{\"info\":{\"id\":\"session-a\",\"cwd\":\"/workspace/renamed\"}}\n");
    const metadata_changed = try indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output);
    try std.testing.expectEqual(@as(usize, 1), metadata_changed.files_indexed);
    var renamed = try storage.getMessageAt(db, allocator, updates_path, 1);
    defer if (renamed) |*message| message.deinit(allocator);
    try std.testing.expect(renamed != null);
    try std.testing.expectEqualStrings("/workspace/renamed", renamed.?.project_dir.?);

    const appended_updates = initial_updates ++
        \\{"method":"session/update","timestamp":"2026-09-02T12:00:02Z","params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Later"}}}}
        \\
    ;
    try writeGrokIndexFixture(updates_path, appended_updates);
    _ = try indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output);
    try std.testing.expectEqual(@as(i64, 3), storage.getMessageCount(db));
    var appended = try storage.getMessageAt(db, allocator, updates_path, 4);
    defer if (appended) |*message| message.deinit(allocator);
    try std.testing.expect(appended != null);
    try std.testing.expectEqualStrings("Later", appended.?.content);

    const truncated =
        \\{"method":"session/update","timestamp":"2026-09-02T12:00:00Z","params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"First"}}}}
        \\{"method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"unfinished"}}}
    ;
    try writeGrokIndexFixture(updates_path, truncated);
    _ = try indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output);
    try std.testing.expectEqual(@as(i64, 3), storage.getMessageCount(db));

    _ = try storage.insertMessage(db, .{
        .file_path = "/outside/sentinel.jsonl",
        .line_number = 1,
        .role = "user",
        .content = "outside root",
    });
    try std.Io.Dir.cwd().deleteFile(runtime.io(), updates_path);
    const removed = try indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output);
    try std.testing.expectEqual(@as(usize, 1), removed.files_deleted);
    try std.testing.expectEqual(@as(i64, 1), storage.getMessageCount(db));
}

test "duplicate Grok identities fail before writes with ordered diagnostics" {
    const allocator = std.testing.allocator;
    const tmpdir = runtime.getEnvVarOwned(allocator, "TMPDIR") catch try allocator.dupe(u8, "/tmp");
    defer allocator.free(tmpdir);
    var namespace: u8 = 0;
    const root = try std.fmt.allocPrint(allocator, "{s}/chatscan-grok-index-duplicate-{x}", .{ tmpdir, @intFromPtr(&namespace) });
    defer allocator.free(root);
    std.Io.Dir.cwd().deleteTree(runtime.io(), root) catch {};
    defer std.Io.Dir.cwd().deleteTree(runtime.io(), root) catch {};

    const a_summary = try std.fmt.allocPrint(allocator, "{s}/a-group/shared/summary.json", .{root});
    defer allocator.free(a_summary);
    const z_summary = try std.fmt.allocPrint(allocator, "{s}/z-group/shared/summary.json", .{root});
    defer allocator.free(z_summary);
    try writeGrokIndexFixture(a_summary, "{\"info\":{\"id\":\"shared\",\"cwd\":\"/workspace/a\"}}\n");
    try writeGrokIndexFixture(z_summary, "{\"info\":{\"id\":\"shared\",\"cwd\":\"/workspace/z\"}}\n");

    const db = try storage.openMemoryWithVec(allocator);
    defer storage.close(db);
    var schema = try storage.initSchema(allocator, db, .{ .embedding_dim = 1024 });
    defer schema.deinit(allocator);
    _ = try storage.insertMessage(db, .{
        .file_path = "/outside/sentinel.jsonl",
        .line_number = 1,
        .role = "user",
        .content = "sentinel",
    });

    var output_buffer: [4096]u8 = undefined;
    var output = std.Io.Writer.fixed(&output_buffer);
    try std.testing.expectError(
        error.DuplicateGrokSessionId,
        indexAllForLlm(allocator, db, root, .grok, null, 16, false, &output),
    );
    try std.testing.expectEqual(@as(i64, 1), storage.getMessageCount(db));
    const diagnostic = output.buffered();
    const a_position = std.mem.indexOf(u8, diagnostic, "/a-group/shared/summary.json").?;
    const z_position = std.mem.indexOf(u8, diagnostic, "/z-group/shared/summary.json").?;
    try std.testing.expect(a_position < z_position);
}
