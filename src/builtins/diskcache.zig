//! `Diskcache f`: f, cached between runs in `.anathamecache/`. The file name is
//! sha256(source of f ++ input data ++ input shape). Only the two most recently
//! used results are kept (an LRU cache of capacity 2): a miss deletes the older ones.
const std = @import("std");
const runtime = @import("../runtime.zig");
const Value = runtime.Value;
const ReservedBumpAllocator = @import("../reserved_bump_allocator.zig").ReservedBumpAllocator;
const Instruction = @import("../parser.zig").Instruction;

const folder = ".anathamecache";

pub fn call(memory: *ReservedBumpAllocator, d: @FieldType(Instruction, "diskcache"), x: Value, y: Value) anyerror!Value {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(d.code);
    hashValue(&hasher, x);
    if (runtime.functionArity(d.function.*) == 2) hashValue(&hasher, y);
    var path_buffer: [folder.len + 1 + 64]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ folder, &std.fmt.bytesToHex(hasher.finalResult(), .lower) });

    const io = std.Io.Threaded.global_single_threaded.io();
    const cwd = std.Io.Dir.cwd();
    const a = memory.allocator();
    if (cwd.readFileAlloc(io, path, a, .unlimited)) |bytes| {
        // The modification time records the last use: reading does not update it.
        // (Dir.setTimestampsNow is unimplemented on Windows; File.setTimestamps works.)
        if (cwd.openFile(io, path, .{ .mode = .read_write })) |file| {
            defer file.close(io);
            file.setTimestamps(io, .{ .modify_timestamp = .now }) catch {};
        } else |_| {}
        var cursor: []const u8 = bytes;
        return deserialize(a, &cursor);
    } else |err| if (err != error.FileNotFound) return err;

    const result = try runtime.evaluateScope(memory, &.{d.function.*}, x, y);
    try cwd.createDirPath(io, folder);
    try keepMostRecent(a, io, cwd);
    var bytes: std.Io.Writer.Allocating = .init(a);
    try serialize(&bytes.writer, result);
    try cwd.writeFile(io, .{ .sub_path = path, .data = bytes.written() });
    return result;
}

/// Delete every entry but the most recently used, making room for the one about to be written.
fn keepMostRecent(a: std.mem.Allocator, io: std.Io, cwd: std.Io.Dir) !void {
    var dir = try cwd.openDir(io, folder, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var newest: ?usize = null;
    var newest_time: i96 = undefined;
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const time = (try dir.statFile(io, entry.name, .{})).mtime.nanoseconds;
        if (newest == null or time > newest_time) {
            newest = names.items.len;
            newest_time = time;
        }
        try names.append(a, try a.dupe(u8, entry.name));
    }
    for (names.items, 0..) |name, i| if (i != newest) try dir.deleteFile(io, name);
}

fn hashValue(hasher: *std.crypto.hash.sha2.Sha256, value: Value) void {
    if (value.tuple) |items| {
        hasher.update("tuple");
        for (items) |item| hashValue(hasher, item);
        return;
    }
    hasher.update(std.mem.sliceAsBytes(value.data));
    hasher.update(std.mem.sliceAsBytes(value.shape));
}

// Format: tag u8 (0 array, 1 tuple). Array: rank u64, shape u64s, data f64s. Tuple: count u64, items.
fn serialize(w: *std.Io.Writer, value: Value) !void {
    if (value.tuple) |items| {
        try w.writeByte(1);
        try w.writeInt(u64, items.len, .little);
        for (items) |item| try serialize(w, item);
        return;
    }
    try w.writeByte(0);
    try w.writeInt(u64, value.shape.len, .little);
    for (value.shape) |dimension| try w.writeInt(u64, dimension, .little);
    for (value.data) |n| try w.writeInt(u64, @bitCast(n), .little);
}

fn deserialize(a: std.mem.Allocator, cursor: *[]const u8) !Value {
    const tag = try take(cursor, 1);
    const count = std.mem.readInt(u64, (try take(cursor, 8))[0..8], .little);
    if (tag[0] == 1) {
        const items = try a.alloc(Value, count);
        for (items) |*item| item.* = try deserialize(a, cursor);
        return .{ .tuple = items };
    }
    const shape = try a.alloc(usize, count);
    var width: usize = 1;
    for (shape) |*dimension| {
        dimension.* = std.mem.readInt(u64, (try take(cursor, 8))[0..8], .little);
        width *= dimension.*;
    }
    const data = try a.alloc(f64, width);
    for (data) |*n| n.* = @bitCast(std.mem.readInt(u64, (try take(cursor, 8))[0..8], .little));
    return .{ .data = data, .shape = shape };
}

fn take(cursor: *[]const u8, n: usize) ![]const u8 {
    if (cursor.len < n) return error.CorruptDiskcache;
    defer cursor.* = cursor.*[n..];
    return cursor.*[0..n];
}
