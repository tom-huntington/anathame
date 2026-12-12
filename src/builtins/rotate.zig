const std = @import("std");
const Value = @import("../runtime.zig").Value;

/// Rotate x left by amount along its trailing axis: `rotate,1` on `[1 2 3 4]` is `[2 3 4 1]`.
/// A vector of amounts rotates that many trailing axes, the last amount the trailing axis,
/// so as many amounts as x has axes rotate every axis. A matrix of amounts is a list of
/// offsets: each row rotates x and the results stack along a new leading axis.
/// On a tuple a scalar amount rotates its elements.
pub fn rotate(a: std.mem.Allocator, x: Value, amount: Value) !Value {
    if (amount.tuple != null) return error.ExpectedArray;
    if (x.tuple) |items| {
        if (amount.shape.len != 0) return error.InvalidInput;
        const rotated = try a.dupe(Value, items);
        if (rotated.len > 0) std.mem.rotate(Value, rotated, wrap(try integer(amount.data[0]), rotated.len));
        return .{ .tuple = rotated };
    }
    return shifts(a, x, amount, null, 0);
}

/// Like rotate, but along the axis before the components of the given rank: the last
/// amount rotates that axis and earlier amounts the axes before it.
pub fn rotateComponents(a: std.mem.Allocator, x: Value, amount: Value, dimensions: usize) !Value {
    if (x.tuple != null or amount.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    return shifts(a, x, amount, null, dimensions);
}

/// Like rotate, but cells shifted in from beyond the ends are the scalar fill instead of wrapping:
/// `rotate.fill,1,0` on `[1 2 3 4]` is `[2 3 4 0]`.
pub fn rotateFill(a: std.mem.Allocator, x: Value, amount: Value, fill: Value) !Value {
    if (x.tuple != null or amount.tuple != null or fill.tuple != null) return error.ExpectedArray;
    if (fill.shape.len != 0 or fill.data.len != 1) return error.InvalidInput;
    return shifts(a, x, amount, fill.data[0], 0);
}

fn integer(number: f64) !i64 {
    const limit: f64 = @floatFromInt(std.math.maxInt(i32));
    if (!std.math.isFinite(number) or @trunc(number) != number or @abs(number) > limit) return error.InvalidInput;
    return @intFromFloat(number);
}

fn wrap(amount: i64, length: usize) usize {
    return @intCast(@mod(amount, @as(i64, @intCast(length))));
}

/// A scalar or vector amount is one offset; each row of a matrix of amounts is an offset,
/// its rotation a cell along a new leading axis.
fn shifts(a: std.mem.Allocator, x: Value, amount: Value, fill: ?f64, dimensions: usize) !Value {
    if (amount.shape.len < 2) return shift(a, x, amount.data, fill, dimensions);
    if (amount.shape.len > 2) return error.InvalidInput;
    const count = amount.shape[0];
    const width = amount.shape[1];
    const data = try a.alloc(f64, try std.math.mul(usize, count, x.data.len));
    for (0..count) |i| {
        const rotated = try shift(a, x, amount.data[i * width ..][0..width], fill, dimensions);
        @memcpy(data[i * x.data.len ..][0..x.data.len], rotated.data);
    }
    return .{ .data = data, .shape = try std.mem.concat(a, usize, &.{ &.{count}, x.shape }) };
}

fn shift(a: std.mem.Allocator, x: Value, amounts: []const f64, fill: ?f64, dimensions: usize) !Value {
    const rank = x.shape.len;
    const end_axis = rank - dimensions;
    if (amounts.len > end_axis) return error.InvalidInput;
    const first_axis = end_axis - amounts.len;
    const offsets = try a.alloc(i64, rank);
    @memset(offsets, 0);
    for (amounts, offsets[first_axis..end_axis]) |number, *offset| offset.* = try integer(number);
    const data = try a.alloc(f64, x.data.len);
    const index = try a.alloc(usize, rank);
    @memset(index, 0);
    for (data) |*cell| {
        // Gather from the source position offset along each rotated axis.
        var source: usize = 0;
        var outside = false;
        for (x.shape, index, offsets) |length, position, offset| {
            const shifted = @as(i64, @intCast(position)) + offset;
            const wrapped: usize = if (fill != null) blk: {
                if (shifted < 0 or shifted >= @as(i64, @intCast(length))) outside = true;
                break :blk if (outside) 0 else @intCast(shifted);
            } else wrap(shifted, length);
            source = source * length + wrapped;
        }
        cell.* = if (outside) fill.? else x.data[source];
        var axis = rank;
        while (axis > 0) {
            axis -= 1;
            index[axis] += 1;
            if (index[axis] < x.shape[axis]) break;
            index[axis] = 0;
        }
    }
    return .{ .data = data, .shape = x.shape };
}
