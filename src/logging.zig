const std = @import("std");
const Value = @import("runtime.zig").Value;
const Mode = @import("display.zig").Mode;

pub fn printResult(a: std.mem.Allocator, result: Value) !void {
    try printArguments(a, result, null, .numbers, "result:\n");
}

pub fn printArguments(a: std.mem.Allocator, x: Value, y: ?Value, mode: Mode, prefix: ?[]const u8) !void {
    // Grid formatting allocates per-cell strings and layout buffers. None of
    // these may outlive logging, even when formatting exhausts the reservation.
    const memory = @import("reserved_bump_allocator.zig").ReservedBumpAllocator.fromAllocator(a);
    const checkpoint = if (memory) |m| m.checkpoint() else 0;
    defer if (memory) |m| m.restore(checkpoint);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var text: std.Io.Writer.Allocating = .init(arena.allocator());
    defer text.deinit();
    formatArguments(arena.allocator(), &text.writer, x, y, mode, prefix) catch |err| switch (err) {
        // The only writer here is Allocating: WriteFailed means buffer OOM.
        error.OutOfMemory, error.WriteFailed => {
            try writeText("Value was not displayed due to not enough memory.\n");
            return;
        },
        else => return err,
    };
    try writeText(text.written());
}

fn formatArguments(a: std.mem.Allocator, writer: *std.Io.Writer, x: Value, y: ?Value, mode: Mode, prefix: ?[]const u8) !void {
    if (prefix) |label| try writer.writeAll(label);
    if (y != null) try writer.writeAll("left arg:\n");
    try writeValue(a, writer, x, mode);
    if (y) |right| {
        try writer.writeAll("\nright arg:\n");
        try writeValue(a, writer, right, mode);
    }
    try writer.writeAll("\n");
}

fn writeValue(a: std.mem.Allocator, writer: *std.Io.Writer, value: Value, mode: Mode) !void {
    if (mode == .numbers) return @import("runtime.zig").writeValueAlloc(a, writer, value);
    return @import("display.zig").writeMode(a, writer, value, mode);
}

fn writeText(text: []const u8) !void {
    @import("console.zig").init();
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.Writer.init(.stdout(), std.Io.Threaded.global_single_threaded.io(), &buffer);
    try @import("console.zig").write(&output.interface, text);
    try output.interface.flush();
}

/// Report completed iterations without converting the counter to a float.
pub fn printIteration(iteration: usize) !void {
    var buffer: [64]u8 = undefined;
    var output = std.Io.File.Writer.init(.stdout(), std.Io.Threaded.global_single_threaded.io(), &buffer);
    try output.interface.print("{d}\n", .{iteration});
    try output.interface.flush();
}

/// Print argument or result shapes using the same labels as value logging.
pub fn printShapes(x: Value, y: ?Value, prefix: ?[]const u8) !void {
    @import("console.zig").init();
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.Writer.init(.stdout(), std.Io.Threaded.global_single_threaded.io(), &buffer);
    const writer = &output.interface;
    if (prefix) |label| try writer.writeAll(label);
    if (y != null) try writer.writeAll("left arg:\n");
    try writeShape(writer, x);
    if (y) |right| {
        try writer.writeAll("\nright arg:\n");
        try writeShape(writer, right);
    }
    try writer.writeAll("\n");
    try writer.flush();
}

fn writeShape(writer: *std.Io.Writer, value: Value) !void {
    if (value.tuple) |items| return writer.print("[{d}]", .{items.len});
    try writer.writeAll("[");
    for (value.shape, 0..) |dimension, i| {
        if (i > 0) try writer.writeAll(" ");
        try writer.print("{d}", .{dimension});
    }
    try writer.writeAll("]");
}
