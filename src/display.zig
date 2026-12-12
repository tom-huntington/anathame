// MIT License
//
// Copyright (c) 2023 Kaikalii
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

//! Array grid layout ported from ../uiua/src/grid_fmt.rs (fmt_array and
//! pad_grid_center). Uiua alternates vertical and horizontal axes, aligns
//! decimal points, and outlines arrays with corners and rank markers.
const std = @import("std");
const Value = @import("runtime.zig").Value;
const Row = std.ArrayList([]const u8);
const Grid = std.ArrayList(Row);

/// How the numbers of an array are shown: as numbers, as Unicode code points,
/// as complex numbers, each the `re im` pair along the trailing axis, or as
/// vectors, each trailing vector written as a strand `1_2_3`.
pub const Mode = enum { numbers, strings, complex, vec };

pub fn write(a: std.mem.Allocator, w: *std.Io.Writer, value: Value) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    return writeMode(a, w, value, .numbers) catch |err| switch (err) {
        error.InvalidInput => unreachable,
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
    };
}

/// Render numeric Unicode scalars using Uiua character-array formatting.
pub fn writeString(a: std.mem.Allocator, w: *std.Io.Writer, value: Value) !void {
    return writeMode(a, w, value, .strings);
}

/// Render the trailing `re im` pairs as complex numbers, as Uiua does.
pub fn writeComplex(a: std.mem.Allocator, w: *std.Io.Writer, value: Value) !void {
    return writeMode(a, w, value, .complex);
}

pub fn writeMode(a: std.mem.Allocator, w: *std.Io.Writer, value: Value, mode: Mode) (std.mem.Allocator.Error || std.Io.Writer.Error || error{InvalidInput})!void {
    if (value.tuple) |tuple| {
        try w.writeAll("tup( ");
        for (tuple, 0..) |item, i| {
            if (i > 0) try w.writeAll(", ");
            try writeMode(a, w, item, mode);
        }
        return w.writeAll(" )");
    }
    // A complex or vector array's trailing axis holds the parts of each element.
    if (mode == .complex and (value.shape.len == 0 or value.shape[value.shape.len - 1] != 2)) return error.InvalidInput;
    if (mode == .vec and (value.shape.len == 0 or value.shape[value.shape.len - 1] == 0)) return writeMode(a, w, value, .numbers);
    const shape = if (mode == .complex or mode == .vec) value.shape[0 .. value.shape.len - 1] else value.shape;
    if (shape.len == 0) switch (mode) {
        .numbers => return w.writeAll(try number(a, value.data[0])),
        .strings => {
            try w.writeByte('@');
            return character(w, value.data[0]);
        },
        .complex => {
            const text = try complexNumber(a, value.data[0], value.data[1]);
            try w.writeAll(text);
            return if (!marked(text)) w.writeAll("ℂ");
        },
        .vec => return w.writeAll(try strand(a, value.data)),
    };
    if (shape.len == 1 and value.data.len == 0) return w.writeAll(switch (mode) {
        .numbers => "[]",
        .strings => "\"\"",
        .complex => "[ℂ]",
        .vec => "[]",
    });
    var grid: Grid = .empty;
    try cells(a, shape, value.data, &grid, mode);
    if (mode == .strings and shape.len == 1) return w.writeAll(grid.items[0].items[0]);
    // Uiua marks a complex array whose elements all look real.
    var real = mode == .complex;
    for (grid.items) |row| for (row.items) |text| {
        if (marked(text)) real = false;
    };
    const columns = grid.items[0].items.len;
    const widths = try a.alloc(usize, columns);
    const lefts = try a.alloc(usize, columns);
    @memset(widths, 0);
    @memset(lefts, 0);
    for (0..columns) |col| {
        var right: ?usize = null;
        for (grid.items) |row| {
            const text = row.items[col];
            const dot = if (mode != .numbers) null else std.mem.indexOfScalar(u8, text, '.');
            lefts[col] = @max(lefts[col], length(if (dot) |d| text[0..d] else text));
            if (dot) |d| right = @max(right orelse 0, length(text[d + 1 ..]));
        }
        widths[col] = lefts[col] + if (right) |r| r + 1 else @as(usize, 0);
    }
    var width: usize = 0;
    for (widths) |n| width += n;
    const vector = shape.len == 1;
    const height = if (vector) 1 else @max(grid.items.len + 2, shape.len + 1);
    const top = (height - grid.items.len + 1) / 2;
    for (0..height) |line| {
        if (line > 0) try w.writeByte('\n');
        if (vector) {
            try w.writeAll(if (real) "[ℂ " else "[");
        } else {
            try w.writeAll(if (line == 0) "╭─" else if (line < shape.len) "╷ " else "  ");
        }
        if (vector or (line >= top and line < top + grid.items.len)) {
            const row = grid.items[if (vector) 0 else line - top];
            for (row.items, 0..) |text, col| {
                const dot = (if (mode != .numbers) null else std.mem.indexOfScalar(u8, text, '.')) orelse text.len;
                // Numbers align right, or on the decimal point; strings and complex numbers align left.
                const pre = if (mode != .numbers) 0 else lefts[col] - length(text[0..dot]);
                try w.splatByteAll(' ', pre);
                try w.writeAll(text);
                try w.splatByteAll(' ', widths[col] - pre - length(text));
            }
        } else if (line == 0 and real) {
            try w.writeAll("ℂ");
            try w.splatByteAll(' ', width - 1);
        } else try w.splatByteAll(' ', width);
        if (vector) try w.writeByte(']') else try w.writeAll(if (line + 1 == height) " ╯" else "  ");
    }
}

fn length(text: []const u8) usize {
    return std.unicode.utf8CountCodepoints(text) catch unreachable;
}

fn number(a: std.mem.Allocator, n: f64) ![]const u8 {
    const positive = @abs(n);
    const sign: []const u8 = if (std.math.signbit(n)) "¯" else "";
    const special: ?[]const u8 = if (std.math.isNan(n)) "NaN" else if (std.math.isInf(n)) "∞" else if (positive == std.math.pi) "π" else if (positive == 2 * std.math.pi) "τ" else if (positive == std.math.pi / 2.0) "η" else if (positive == std.math.e) "e" else null;
    if (special) |s| return std.fmt.allocPrint(a, "{s}{s}", .{ sign, s });
    return std.fmt.allocPrint(a, "{s}{d}", .{ sign, positive });
}

/// Whether the text of a complex element shows it is complex.
fn marked(text: []const u8) bool {
    return std.mem.indexOfScalar(u8, text, 'i') != null or std.mem.indexOf(u8, text, "ℂ") != null;
}

/// Formats a vector as a strand: `1_2_3`.
fn strand(a: std.mem.Allocator, data: []const f64) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(a);
    for (data, 0..) |n, i| {
        if (i > 0) try text.writer.writeByte('_');
        try text.writer.writeAll(try number(a, n));
    }
    return text.written();
}

/// Formats `re + im i` as ../uiua/src/grid_fmt/scalar.rs does: `3`, `2i`, `¯i`, `1+2i`, `1-i`.
fn complexNumber(a: std.mem.Allocator, re: f64, im: f64) ![]const u8 {
    if (@abs(im) == 0) return number(a, re);
    if (@abs(re) == 0) {
        if (im == 1) return "i";
        if (im == -1) return "¯i";
        return std.fmt.allocPrint(a, "{s}i", .{try number(a, im)});
    }
    const magnitude = if (@abs(im) == 1) "" else try number(a, @abs(im));
    return std.fmt.allocPrint(a, "{s}{s}{s}i", .{ try number(a, re), if (im < 0) "-" else "+", magnitude });
}

fn cells(a: std.mem.Allocator, shape: []const usize, data: []const f64, grid: *Grid, mode: Mode) (std.mem.Allocator.Error || std.Io.Writer.Error || error{InvalidInput})!void {
    if (data.len == 0) {
        var text: std.Io.Writer.Allocating = .init(a);
        for (shape, 0..) |dim, i| {
            if (i > 0) try text.writer.writeAll("×");
            try text.writer.print("{d}", .{dim});
        }
        try text.writer.writeAll(switch (mode) {
            .numbers => " ℝ",
            .strings => " @",
            .complex => " ℂ",
            .vec => " ℝ",
        });
        var row: Row = .empty;
        try row.append(a, text.written());
        try grid.append(a, row);
        return;
    }
    if (shape.len == 1) {
        var row: Row = .empty;
        if (mode == .strings) {
            var text: std.Io.Writer.Allocating = .init(a);
            try text.writer.writeByte('"');
            for (data) |n| try character(&text.writer, n);
            try text.writer.writeByte('"');
            try row.append(a, text.written());
            try grid.append(a, row);
            return;
        }
        const size = data.len / shape[0];
        for (0..shape[0]) |i| {
            const text = switch (mode) {
                .complex => try complexNumber(a, data[2 * i], data[2 * i + 1]),
                .vec => try strand(a, data[i * size ..][0..size]),
                else => try number(a, data[i]),
            };
            try row.append(a, if (i == 0) text else try std.fmt.allocPrint(a, " {s}", .{text}));
        }
        try grid.append(a, row);
        return;
    }
    const start = grid.items.len;
    const stride = data.len / shape[0];
    for (0..shape[0]) |i| {
        if (i > 0 and shape.len > 2 and shape.len % 2 == 0) {
            for (0..(shape.len - 2) / 2) |_| {
                var row: Row = .empty;
                try row.appendNTimes(a, " ", grid.items[grid.items.len - 1].items.len);
                try grid.append(a, row);
            }
        }
        const before = grid.items.len;
        try cells(a, shape[1..], data[i * stride ..][0..stride], grid, mode);
        if (i > 0 and shape.len > 2 and shape.len % 2 == 1) {
            var max_width: usize = 0;
            for (grid.items) |row| for (row.items) |text| {
                max_width = @max(max_width, length(text));
            };
            const divisor: usize = if (max_width > 10) 1 else 2;
            const gap = try a.alloc(u8, (shape.len + divisor - 1) / divisor);
            @memset(gap, ' ');
            // Appending cells may move a row's storage, but not the grid itself.
            for (before..grid.items.len, start..) |source, target| {
                const row = grid.items[source];
                try grid.items[target].append(a, gap);
                try grid.items[target].appendSlice(a, row.items);
            }
            grid.shrinkRetainingCapacity(before);
        }
    }
}

fn character(w: *std.Io.Writer, n: f64) (std.Io.Writer.Error || error{InvalidInput})!void {
    if (!std.math.isFinite(n) or n < 0 or n > 0x10ffff or @trunc(n) != n)
        return error.InvalidInput;
    const cp: u21 = @intFromFloat(n);
    var bytes: [4]u8 = undefined;
    const count = std.unicode.utf8Encode(cp, &bytes) catch return error.InvalidInput;
    switch (cp) {
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0 => try w.writeAll("\\0"),
        '\\' => try w.writeAll("\\\\"),
        0x2ffff => try w.writeAll("\\∅"),
        0x2fffe => try w.writeAll("\\⊥"),
        0x10ffff => try w.writeAll("\\_"),
        else => if (cp < 0x20 or (cp >= 0x7f and cp <= 0x9f)) {
            if (cp < 128) try w.print("\\x{x:0>2}", .{cp}) else try w.print("\\u{x:0>4}", .{cp});
        } else try w.writeAll(bytes[0..count]),
    }
}
