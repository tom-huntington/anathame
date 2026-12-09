const std = @import("std");
const Value = @import("../runtime.zig").Value;

/// Extend the leading dimensions of x to at least the sizes in shape, filling new cells with fill.
/// A negative size pads that dimension on the left instead of the right. A scalar shape
/// applies to the leading dimension only.
pub fn pad(a: std.mem.Allocator, x: Value, shape: Value, fill: Value) !Value {
    if (x.tuple != null or shape.tuple != null or fill.tuple != null) return error.ExpectedArray;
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
