const std = @import("std");
const Value = @import("../runtime.zig").Value;

/// Extend the leading dimensions of x to at least the sizes in shape, filling new cells with fill.
/// A negative size pads that dimension on the left instead of the right. A scalar shape
/// applies to the leading dimension only.
/// A rank 2 shape of shape [n 2] instead gives, for each of the n leading axes, the amount
/// to add to its start and to its end; a negative amount trims that many cells instead.
pub fn pad(a: std.mem.Allocator, x: Value, shape: Value, fill: Value) !Value {
    if (x.tuple != null or shape.tuple != null or fill.tuple != null) return error.ExpectedArray;
    if (shape.shape.len == 2) return padEnds(a, x, shape, fill);
    if (x.shape.len == 0 or shape.shape.len > 1 or shape.data.len > x.shape.len or
        fill.shape.len != 0 or fill.data.len != 1) return error.InvalidInput;
    const new_shape = try a.dupe(usize, x.shape);
    const offsets = try a.alloc(usize, x.shape.len);
    @memset(offsets, 0);
    var changed = false;
    for (shape.data, 0..) |number, axis| {
        const size = @abs(number);
        if (!std.math.isFinite(number) or @trunc(number) != number or
            size >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
        const length: usize = @intFromFloat(size);
        if (length <= x.shape[axis]) continue;
        new_shape[axis] = length;
        if (number < 0) offsets[axis] = length - x.shape[axis];
        changed = true;
    }
    if (!changed) return x;
    // Trailing dimensions that are not padded are copied as contiguous blocks.
    const padded_axes = shape.data.len;
    var block: usize = 1;
    for (x.shape[padded_axes..]) |dimension| block = try std.math.mul(usize, block, dimension);
    var total: usize = block;
    for (new_shape[0..padded_axes]) |dimension| total = try std.math.mul(usize, total, dimension);
    const data = try a.alloc(f64, total);
    @memset(data, fill.data[0]);
    if (x.data.len == 0) return .{ .data = data, .shape = new_shape };
    const blocks = x.data.len / block;
    for (0..blocks) |source_block| {
        // Map the source block's multi-index into the padded array.
        var remaining = source_block;
        var target: usize = 0;
        var stride: usize = 1;
        var axis = padded_axes;
        while (axis > 0) {
            axis -= 1;
            const index = remaining % x.shape[axis];
            remaining /= x.shape[axis];
            target += (index + offsets[axis]) * stride;
            stride *= new_shape[axis];
        }
        @memcpy(data[target * block ..][0..block], x.data[source_block * block ..][0..block]);
    }
    return .{ .data = data, .shape = new_shape };
}

/// Add before[axis] cells to the start and after[axis] cells to the end of each leading axis,
/// where amounts is an [n 2] array of before/after pairs. Negative amounts trim.
fn padEnds(a: std.mem.Allocator, x: Value, amounts: Value, fill: Value) !Value {
    const axes = amounts.shape[0];
    if (x.shape.len == 0 or amounts.shape[1] != 2 or axes > x.shape.len or
        fill.shape.len != 0 or fill.data.len != 1) return error.InvalidInput;
    const new_shape = try a.dupe(usize, x.shape);
    const before = try a.alloc(i64, axes);
    const limit: f64 = @floatFromInt(std.math.maxInt(i32));
    for (0..axes) |axis| {
        var pair: [2]i64 = undefined;
        for (&pair, amounts.data[axis * 2 ..][0..2]) |*amount, number| {
            if (!std.math.isFinite(number) or @trunc(number) != number or @abs(number) > limit) return error.InvalidInput;
            amount.* = @intFromFloat(number);
        }
        const length = @as(i64, @intCast(x.shape[axis])) + pair[0] + pair[1];
        if (length < 0) return error.InvalidInput;
        new_shape[axis] = @intCast(length);
        before[axis] = pair[0];
    }
    // Trailing dimensions that are not padded are copied as contiguous blocks.
    var block: usize = 1;
    for (x.shape[axes..]) |dimension| block = try std.math.mul(usize, block, dimension);
    var total: usize = block;
    for (new_shape[0..axes]) |dimension| total = try std.math.mul(usize, total, dimension);
    const data = try a.alloc(f64, total);
    @memset(data, fill.data[0]);
    if (x.data.len == 0 or total == 0) return .{ .data = data, .shape = new_shape };
    const blocks = x.data.len / block;
    source: for (0..blocks) |source_block| {
        // Map the source block's multi-index into the result, skipping trimmed cells.
        var remaining = source_block;
        var target: usize = 0;
        var stride: usize = 1;
        var axis = axes;
        while (axis > 0) {
            axis -= 1;
            const index = @as(i64, @intCast(remaining % x.shape[axis])) + before[axis];
            remaining /= x.shape[axis];
            if (index < 0 or index >= @as(i64, @intCast(new_shape[axis]))) continue :source;
            target += @as(usize, @intCast(index)) * stride;
            stride *= new_shape[axis];
        }
        @memcpy(data[target * block ..][0..block], x.data[source_block * block ..][0..block]);
    }
    return .{ .data = data, .shape = new_shape };
}