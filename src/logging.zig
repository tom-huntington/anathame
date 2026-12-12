const std = @import("std");
const Value = @import("runtime.zig").Value;
const Mode = @import("display.zig").Mode;

pub fn printResult(a: std.mem.Allocator, result: Value) !void {
    try printArguments(a, result, null, .numbers, "result:\n");
}

pub fn printArguments(a: std.mem.Allocator, x: Value, y: ?Value, mode: Mode, prefix: ?[]const u8) !void {
    const format: Format = switch (mode) {
        .numbers => .numbers,
        .strings => .strings,
        .complex => .complex,
        .vec => .vec,
    };
    return printFormatted(a, x, y, format, format, prefix);
}

/// How `Debug` shows a value: as `Mode` does, or only its shape.
pub const Format = enum { numbers, strings, complex, vec, shape };

/// Print x, and y when given, each in its own format.
pub fn printFormatted(a: std.mem.Allocator, x: Value, y: ?Value, x_format: Format, y_format: Format, prefix: ?[]const u8) !void {
    // Grid formatting allocates per-cell strings and layout buffers. None of
    // these may outlive logging, even when formatting exhausts the reservation.
    const memory = @import("reserved_bump_allocator.zig").ReservedBumpAllocator.fromAllocator(a);
    const checkpoint = if (memory) |m| m.checkpoint() else 0;
    defer if (memory) |m| m.restore(checkpoint);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var text: std.Io.Writer.Allocating = .init(arena.allocator());
    defer text.deinit();
    formatArguments(arena.allocator(), &text.writer, x, y, x_format, y_format, prefix) catch |err| switch (err) {
        // The only writer here is Allocating: WriteFailed means buffer OOM.
        error.OutOfMemory, error.WriteFailed => {
            try writeText("Value was not displayed due to not enough memory.\n");
            return;
        },
        else => return err,
    };
    try writeText(text.written());
}

fn formatArguments(a: std.mem.Allocator, writer: *std.Io.Writer, x: Value, y: ?Value, x_format: Format, y_format: Format, prefix: ?[]const u8) !void {
    if (prefix) |label| try writer.writeAll(label);
    if (y != null) try writer.writeAll("left arg:\n");
    try writeValue(a, writer, x, x_format);
    if (y) |right| {
        try writer.writeAll("\nright arg:\n");
        try writeValue(a, writer, right, y_format);
    }
    try writer.writeAll("\n");
}

fn writeValue(a: std.mem.Allocator, writer: *std.Io.Writer, value: Value, format: Format) !void {
    return switch (format) {
        .numbers => @import("runtime.zig").writeValueAlloc(a, writer, value),
        .strings => @import("display.zig").writeMode(a, writer, value, .strings),
        .complex => @import("display.zig").writeMode(a, writer, value, .complex),
        .vec => @import("display.zig").writeMode(a, writer, value, .vec),
        .shape => writeShape(writer, value),
    };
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
