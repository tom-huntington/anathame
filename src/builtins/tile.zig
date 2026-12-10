const std = @import("std");
const Value = @import("../runtime.zig").Value;

/// Repeat x along each axis: the result's shape is x's shape times repeats elementwise,
/// `tile,[2 3]` on a 2×2 matrix gives a 4×6 matrix of copies. Like rotate, fewer repeats than
/// axes tile the trailing axes; more repeats than axes treat x as having leading axes of length 1.
pub fn tile(a: std.mem.Allocator, x: Value, repeats: Value) !Value {
    if (x.tuple != null or repeats.tuple != null) return error.ExpectedArray;
    if (repeats.shape.len > 1) return error.InvalidInput;
    const rank = @max(x.shape.len, repeats.data.len);
    const old = try a.alloc(usize, rank);
    @memset(old, 1);
    @memcpy(old[rank - x.shape.len ..], x.shape);
    const shape = try a.alloc(usize, rank);
    @memcpy(shape, old);
    for (repeats.data, shape[rank - repeats.data.len ..]) |number, *length| length.* *= try count(number);
    var size: usize = 1;
    for (shape) |length| size *= length;
    const data = try a.alloc(f64, size);
    const index = try a.alloc(usize, rank);
    @memset(index, 0);
    for (data) |*cell| {
        // Each result position reads the source position it wraps onto.
        var source: usize = 0;
        for (old, index) |length, position| source = source * length + position % length;
        cell.* = x.data[source];
        var axis = rank;
        while (axis > 0) {
            axis -= 1;
            index[axis] += 1;
            if (index[axis] < shape[axis]) break;
            index[axis] = 0;
        }
    }
    return .{ .data = data, .shape = shape };
}

fn count(number: f64) !usize {
    const limit: f64 = @floatFromInt(std.math.maxInt(i32));
    if (!std.math.isFinite(number) or @trunc(number) != number or number < 0 or number > limit) return error.InvalidInput;
    return @intFromFloat(number);
}
