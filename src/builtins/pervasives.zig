//! Elementwise scalar operations that preserve array shape.

const std = @import("std");
const Value = @import("../runtime.zig").Value;

pub fn sq(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return mul(a, x, x);
}

pub fn add(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .add);
}

pub fn mul(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .multiply);
}

pub fn sub(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .subtract);
}

/// Nonzero values are true; boolean operations always return zero or one.
pub fn @"and"(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .boolean_and);
}

pub fn @"or"(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .boolean_or);
}

pub fn div(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .divide);
}

pub fn floor(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .floor);
}

/// Round each element up to the nearest integer: `[1.2 ¯1.5 3] |> ceil` is `[2 ¯1 3]`.
pub fn ceil(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .ceil);
}

pub fn abs(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .abs);
}

pub fn negate(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .negate);
}

/// Uiua not: subtract each element from one, preserving the array's shape.
pub fn not(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .not);
}

/// Uiua sign: -1, 0 or 1 by the sign of each element; NaN stays NaN.
pub fn sign(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .sign);
}

/// Reciprocal of each element: `[2 4] |> inv` is `[0.5 0.25]`. `inv.mat` inverts matrices instead.
pub fn inv(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .reciprocal);
}

/// Round each element to the nearest integer, halves away from zero: `[1.5 ¯2.5 0.4] |> round` is `[2 ¯3 0]`.
pub fn round(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unary(a, x, .round);
}

/// Radical (square-free kernel) of each element: the product of its distinct prime factors.
/// `[72 1000 30 1 0] |> radical` is `[6 10 30 1 0]`. Elements must be non-negative integers; 0, NaN and
/// infinities give 0. Only prime divisors up to 97 are tried, so an element whose cofactor is not
/// then known to be prime (at least 101², 10201) is an error.
pub fn radical(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.InvalidInput;
    const data = try a.alloc(f64, x.data.len);
    for (x.data, data) |item, *output| {
        if (!std.math.isFinite(item) or item == 0) {
            output.* = 0;
            continue;
        }
        if (!(item > 0) or item != @floor(item) or item > 9007199254740992) return error.InvalidInput;
        var n: u64 = @intFromFloat(item);
        var result: u64 = 1;
        var p: u64 = 2;
        while (p <= 97 and p * p <= n) : (p += if (p == 2) 1 else 2) {
            if (n % p != 0) continue;
            result *= p;
            while (n % p == 0) n /= p;
        }
        if (n >= 101 * 101) return error.InvalidInput;
        output.* = @floatFromInt(result * n);
    }
    return .{ .data = data, .shape = try a.dupe(usize, x.shape) };
}

fn unary(a: std.mem.Allocator, x: Value, comptime op: enum { floor, ceil, round, abs, negate, not, sign, reciprocal }) !Value {
    if (x.tuple != null) return error.InvalidInput;
    const data = try a.alloc(f64, x.data.len);
    for (x.data, data) |item, *output| output.* = switch (op) {
        .floor => @floor(item),
        .ceil => @ceil(item),
        .round => @round(item),
        .abs => @abs(item),
        .negate => -item,
        .not => 1 - item,
        .reciprocal => 1 / item,
        .sign => if (std.math.isNan(item)) item else std.math.sign(item),
    };
    return .{ .data = data, .shape = try a.dupe(usize, x.shape) };
}

pub fn mod(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .modulo);
}

/// Elementwise equality with numpy broadcasting. A tuple counts as a leading axis of its items
/// (a one-item tuple stretches), and the result is always an array of bools.
pub fn equals(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return equalsComponents(a, x, y, 0);
}

/// Compare whole rank-`dimensions` cells, broadcasting the frames around them: `equals.vec`
/// gives one bool per vector pair. Cells of different shapes are unequal.
pub fn equalsComponents(a: std.mem.Allocator, x: Value, y: Value, dimensions: usize) !Value {
    if (x.tuple != null or y.tuple != null) {
        const x_count = if (x.tuple) |items| items.len else 1;
        const y_count = if (y.tuple) |items| items.len else 1;
        const count = if (x.tuple == null or x_count == 1) y_count else if (y.tuple == null or y_count == 1 or y_count == x_count) x_count else return error.ShapeMismatch;
        const results = try a.alloc(Value, count);
        for (results, 0..) |*result, i| {
            const left = if (x.tuple) |items| items[if (items.len == 1) 0 else i] else x;
            const right = if (y.tuple) |items| items[if (items.len == 1) 0 else i] else y;
            result.* = try equalsComponents(a, left, right, dimensions);
            if (!std.mem.eql(usize, result.shape, results[0].shape)) return error.ShapeMismatch;
        }
        const cell_shape: []const usize = if (count > 0) results[0].shape else &.{};
        var data: std.ArrayList(f64) = .empty;
        for (results) |result| try data.appendSlice(a, result.data);
        return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, cell_shape }) };
    }
    if (dimensions == 0) return arithmetic(a, x, y, .equal);
    if (x.shape.len < dimensions or y.shape.len < dimensions) return error.InvalidAxis;
    // Broadcast cell indices over the frames, then compare the paired cells whole.
    const x_frame = x.shape[0 .. x.shape.len - dimensions];
    const y_frame = y.shape[0 .. y.shape.len - dimensions];
    const x_cell = x.shape[x_frame.len..];
    const y_cell = y.shape[y_frame.len..];
    const x_size = cellSize(x_cell);
    const y_size = cellSize(y_cell);
    const Pair = struct {
        fn f(l: f64, r: f64, out: *[2]f64) void {
            out.* = .{ l, r };
        }
    };
    const pairs = try broadcastZip(a, try indices(a, x_frame), try indices(a, y_frame), "equals", 2, Pair.f);
    const same_shape = std.mem.eql(usize, x_cell, y_cell);
    const data = try a.alloc(f64, pairs.data.len / 2);
    for (data, 0..) |*output, i| {
        const l: usize = @intFromFloat(pairs.data[2 * i]);
        const r: usize = @intFromFloat(pairs.data[2 * i + 1]);
        output.* = @floatFromInt(@intFromBool(same_shape and std.mem.eql(f64, x.data[l * x_size ..][0..x_size], y.data[r * y_size ..][0..y_size])));
    }
    return .{ .data = data, .shape = pairs.shape[0 .. pairs.shape.len - 1] };
}

fn cellSize(shape: []const usize) usize {
    var size: usize = 1;
    for (shape) |dim| size *= dim;
    return size;
}

/// An array of the given shape holding each position's row-major index.
fn indices(a: std.mem.Allocator, shape: []const usize) !Value {
    const data = try a.alloc(f64, cellSize(shape));
    for (data, 0..) |*item, i| item.* = @floatFromInt(i);
    return .{ .data = data, .shape = shape };
}

pub fn not_eq(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .not_equal);
}

pub fn max(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .maximum);
}

pub fn min(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .minimum);
}

/// `x` raised to the power `y`, elementwise with numpy broadcasting.
pub fn power(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .power);
}

/// The logarithm of `x` in base `y`, elementwise with numpy broadcasting.
pub fn log(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .log);
}

const ArithmeticOp = enum { add, multiply, subtract, divide, power, log, modulo, equal, not_equal, less, greater, less_eq, greater_eq, maximum, minimum, boolean_and, boolean_or };

/// Numpy-style broadcasting: shapes align on trailing axes, missing leading
/// axes repeat, and a length-1 axis stretches to match the other argument.
fn arithmetic(a: std.mem.Allocator, x: Value, y: Value, comptime op: ArithmeticOp) !Value {
    const Combine = struct {
        fn f(l: f64, r: f64, out: *[1]f64) void {
            out[0] = scalar(op, l, r);
        }
    };
    return broadcastZip(a, x, y, "arithmetic", 1, Combine.f);
}

/// Broadcast `x` and `y` to a common shape (numpy rules) and call `combine` on each pair of
/// elements. Each call writes `width` values; when `width` exceeds 1 they form a new trailing axis.
pub fn broadcastZip(a: std.mem.Allocator, x: Value, y: Value, comptime context: []const u8, comptime width: usize, comptime combine: fn (f64, f64, *[width]f64) void) !Value {
    if (x.tuple != null or y.tuple != null) return error.InvalidInput;
    const rank = @max(x.shape.len, y.shape.len);
    const extra: usize = if (width == 1) 0 else 1;
    const shape = try a.alloc(usize, rank + extra);
    errdefer a.free(shape);
    if (extra == 1) shape[rank] = width;
    // Element strides into each argument; zero along broadcast axes.
    const strides = try a.alloc(usize, 2 * rank);
    defer a.free(strides);
    const x_strides = strides[0..rank];
    const y_strides = strides[rank..];
    var x_stride: usize = 1;
    var y_stride: usize = 1;
    var k = rank;
    while (k > 0) {
        k -= 1;
        const xd = trailingDim(x.shape, rank, k);
        const yd = trailingDim(y.shape, rank, k);
        shape[k] = if (xd == yd or yd == 1) xd else if (xd == 1) yd else return @import("../runtime.zig").shapeMismatch(context, &.{ x, y });
        x_strides[k] = if (xd == 1) 0 else x_stride;
        y_strides[k] = if (yd == 1) 0 else y_stride;
        x_stride *= xd;
        y_stride *= yd;
    }
    var count: usize = 1;
    for (shape[0..rank]) |d| count *= d;
    const data = try a.alloc(f64, count * width);
    errdefer a.free(data);
    if (count == 0) return .{ .data = data, .shape = shape };
    const index = try a.alloc(usize, rank);
    defer a.free(index);
    @memset(index, 0);
    var xi: usize = 0;
    var yi: usize = 0;
    for (0..count) |i| {
        combine(x.data[xi], y.data[yi], data[i * width ..][0..width]);
        // Advance the multi-index like an odometer, last axis fastest.
        var j = rank;
        while (j > 0) {
            j -= 1;
            index[j] += 1;
            xi += x_strides[j];
            yi += y_strides[j];
            if (index[j] < shape[j]) break;
            index[j] = 0;
            xi -= x_strides[j] * shape[j];
            yi -= y_strides[j] * shape[j];
        }
    }
    return .{ .data = data, .shape = shape };
}

/// The length of axis `k` of a shape right-aligned to `rank` axes; missing axes are 1.
fn trailingDim(shape: []const usize, rank: usize, k: usize) usize {
    const offset = rank - shape.len;
    return if (k < offset) 1 else shape[k - offset];
}

inline fn scalar(comptime op: ArithmeticOp, x: f64, y: f64) f64 {
    return switch (op) {
        .boolean_and => @floatFromInt(@intFromBool(x != 0) & @intFromBool(y != 0)),
        .boolean_or => @floatFromInt(@intFromBool(x != 0) | @intFromBool(y != 0)),
        .add => x + y,
        .multiply => x * y,
        .maximum => @max(x, y),
        .minimum => @min(x, y),
        .subtract => x - y,
        .divide => x / y,
        .power => std.math.pow(f64, x, y),
        .log => @log(x) / @log(y),
        .modulo => if (y == 0) std.math.nan(f64) else @mod(x, y),
        .less => @floatFromInt(@intFromBool(x < y)),
        .greater => @floatFromInt(@intFromBool(x > y)),
        .less_eq => @floatFromInt(@intFromBool(x <= y)),
        .greater_eq => @floatFromInt(@intFromBool(x >= y)),
        .equal => @floatFromInt(@intFromBool(x == y)),
        .not_equal => @floatFromInt(@intFromBool(x != y)),
    };
}

pub fn less(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .less);
}

pub fn greater(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .greater);
}

pub fn less_eq(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .less_eq);
}

pub fn greater_eq(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return arithmetic(a, x, y, .greater_eq);
}
