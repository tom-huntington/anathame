//! Operations whose behavior depends on an axis or component.
//! Existing conventions are preserved here pending the general axis-selector implementation.

const std = @import("std");
const Value = @import("../runtime.zig").Value;

/// Keep first occurrences independently in each trailing-axis vector.
/// On a tuple, keep the first occurrence of each item, comparing items by shape and data.
pub fn deduplicate(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple) |items| return deduplicateTuple(a, items);
    if (x.shape.len == 0) return x;
    return deduplicateComponents(a, x, 0);
}

fn numberKey(item: f64) u64 {
    // Uiua considers all NaNs equal, as well as signed zeros.
    return if (std.math.isNan(item)) 0x7ff8000000000000 else if (item == 0) 0 else @bitCast(item);
}

const ValueContext = struct {
    fn update(hasher: *std.hash.Wyhash, value: Value) void {
        if (value.tuple) |items| {
            hasher.update(std.mem.asBytes(&items.len));
            for (items) |item| update(hasher, item);
            return;
        }
        hasher.update(std.mem.sliceAsBytes(value.shape));
        for (value.data) |item| {
            const bits = numberKey(item);
            hasher.update(std.mem.asBytes(&bits));
        }
    }
    pub fn hash(_: @This(), value: Value) u64 {
        var hasher = std.hash.Wyhash.init(0);
        update(&hasher, value);
        return hasher.final();
    }
    pub fn eql(self: @This(), lhs: Value, rhs: Value) bool {
        if ((lhs.tuple == null) != (rhs.tuple == null)) return false;
        if (lhs.tuple) |l| {
            const r = rhs.tuple.?;
            if (l.len != r.len) return false;
            for (l, r) |li, ri| if (!self.eql(li, ri)) return false;
            return true;
        }
        if (!std.mem.eql(usize, lhs.shape, rhs.shape) or lhs.data.len != rhs.data.len) return false;
        for (lhs.data, rhs.data) |l, r| if (numberKey(l) != numberKey(r)) return false;
        return true;
    }
};

fn deduplicateTuple(a: std.mem.Allocator, items: []const Value) !Value {
    var seen: std.HashMap(Value, void, ValueContext, std.hash_map.default_max_load_percentage) = .init(a);
    defer seen.deinit();
    var unique: std.ArrayList(Value) = .empty;
    defer unique.deinit(a);
    for (items) |item| {
        const entry = try seen.getOrPut(item);
        if (!entry.found_existing) try unique.append(a, item);
    }
    return .{ .tuple = try unique.toOwnedSlice(a) };
}

/// Deduplicate cells along the axis preceding the selected component dimensions.
pub fn deduplicateComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    var cell_size: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    var groups: usize = 1;
    for (x.shape[0..axis]) |dim| groups = try std.math.mul(usize, groups, dim);
    const Context = struct {
        const key = numberKey;
        pub fn hash(_: @This(), items: []const f64) u64 {
            var hasher = std.hash.Wyhash.init(0);
            for (items) |item| {
                const bits = key(item);
                hasher.update(std.mem.asBytes(&bits));
            }
            return hasher.final();
        }
        pub fn eql(_: @This(), lhs: []const f64, rhs: []const f64) bool {
            if (lhs.len != rhs.len) return false;
            for (lhs, rhs) |l, r| if (key(l) != key(r)) return false;
            return true;
        }
    };
    var seen: std.HashMap([]const f64, void, Context, std.hash_map.default_max_load_percentage) = .init(a);
    defer seen.deinit();
    var data: std.ArrayList(f64) = .empty;
    defer data.deinit(a);
    var result_width: ?usize = null;
    for (0..groups) |group| {
        seen.clearRetainingCapacity();
        var unique_count: usize = 0;
        for (0..width) |i| {
            const start = (group * width + i) * cell_size;
            const cell = x.data[start..][0..cell_size];
            const entry = try seen.getOrPut(cell);
            if (!entry.found_existing) {
                try data.appendSlice(a, cell);
                unique_count += 1;
            }
        }
        if (result_width) |expected| {
            if (unique_count != expected) return error.ShapeMismatch;
        } else result_width = unique_count;
    }
    const shape = try a.dupe(usize, x.shape);
    errdefer a.free(shape);
    shape[axis] = result_width orelse width;
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Set difference: the scalars of each trailing vector of x that are not
/// anywhere in y, in their original order (duplicates in x are kept).
/// Every trailing vector must keep the same number of scalars.
pub fn difference(a: std.mem.Allocator, x: Value, y: Value) !Value {
    if (x.tuple != null or y.tuple != null) return error.ExpectedArray;
    var exclude: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer exclude.deinit(a);
    for (y.data) |item| try exclude.put(a, numberKey(item), {});
    const rank = x.shape.len;
    const width = if (rank == 0) 1 else x.shape[rank - 1];
    const groups = if (width == 0) 0 else x.data.len / width;
    var data: std.ArrayList(f64) = .empty;
    defer data.deinit(a);
    var result_width: ?usize = null;
    for (0..groups) |group| {
        var kept: usize = 0;
        for (x.data[group * width ..][0..width]) |item| {
            if (exclude.contains(numberKey(item))) continue;
            try data.append(a, item);
            kept += 1;
        }
        if (result_width) |expected| {
            if (kept != expected) return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ x, y });
        } else result_width = kept;
    }
    const shape = try a.dupe(usize, if (rank == 0) &.{1} else x.shape);
    errdefer a.free(shape);
    shape[shape.len - 1] = result_width orelse 0;
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Merge a list of half-open intervals `[start, end)`, the rows of a `[n 2]` matrix, into the
/// fewest disjoint intervals covering the same points, sorted by start. Intervals need not be
/// sorted; overlapping and touching ones (`[a b)` and `[b c)`) merge, and empty ones (`start = end`)
/// are dropped. Leading axes are batched, and every batch must merge to the same number of intervals.
pub fn @"canonicalize.intervals"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    const rank = x.shape.len;
    if (rank < 2 or x.shape[rank - 1] != 2) return error.InvalidInput;
    const rows = x.shape[rank - 2];
    const groups = if (rows == 0) 0 else x.data.len / (2 * rows);
    const intervals = try a.alloc([2]f64, rows);
    defer a.free(intervals);
    var data: std.ArrayList(f64) = .empty;
    defer data.deinit(a);
    var result_count: ?usize = null;
    for (0..groups) |group| {
        for (intervals, 0..) |*interval, i| {
            const start = x.data[(group * rows + i) * 2];
            const end = x.data[(group * rows + i) * 2 + 1];
            if (std.math.isNan(start) or std.math.isNan(end) or start > end) return error.InvalidInput;
            interval.* = .{ start, end };
        }
        std.mem.sort([2]f64, intervals, {}, struct {
            fn less(_: void, l: [2]f64, r: [2]f64) bool {
                return l[0] < r[0];
            }
        }.less);
        var merged: usize = 0;
        var current: ?[2]f64 = null;
        for (intervals) |interval| {
            if (interval[0] == interval[1]) continue;
            if (current) |*c| {
                if (interval[0] <= c[1]) {
                    c[1] = @max(c[1], interval[1]);
                    continue;
                }
                try data.appendSlice(a, c);
                merged += 1;
            }
            current = interval;
        }
        if (current) |c| {
            try data.appendSlice(a, &c);
            merged += 1;
        }
        if (result_count) |expected| {
            if (merged != expected) return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{x});
        } else result_count = merged;
    }
    const shape = try a.dupe(usize, x.shape);
    errdefer a.free(shape);
    shape[rank - 2] = result_count orelse 0;
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Euclidean distance, reducing the trailing axis after pervasive subtraction.
/// Scalars return their absolute difference; empty vectors have distance zero.
pub fn distance(a: std.mem.Allocator, x: Value, y: Value) !Value {
    const result = try quadrance(a, x, y);
    for (@constCast(result.data)) |*item| item.* = @sqrt(item.*);
    return result;
}

/// Squared Euclidean distance, reducing the trailing axis after pervasive subtraction.
/// Scalars return their squared difference; empty vectors have quadrance zero.
pub fn quadrance(a: std.mem.Allocator, x: Value, y: Value) !Value {
    const deltas = try @import("pervasives.zig").sub(a, x, y);
    defer a.free(deltas.data);
    defer a.free(deltas.shape);
    const rank = deltas.shape.len;
    const shape = deltas.shape[0 .. rank - @intFromBool(rank != 0)];
    var cells: usize = 1;
    for (shape) |dim| cells = try std.math.mul(usize, cells, dim);
    const width = if (rank == 0) 1 else deltas.shape[rank - 1];
    const data = try a.alloc(f64, cells);
    errdefer a.free(data);
    for (data, 0..) |*result, cell| {
        var sum: f64 = 0;
        for (deltas.data[cell * width ..][0..width]) |delta| sum += delta * delta;
        result.* = sum;
    }
    return .{ .data = data, .shape = try a.dupe(usize, shape) };
}

/// Keep every nth element along the trailing axis, starting with the first.
pub fn stride(a: std.mem.Allocator, x: Value, step: Value) !Value {
    return strideAxis(a, x, step, 1);
}

/// Keep every nth row along axis -2 in each outer cell.
pub fn @"stride.vec"(a: std.mem.Allocator, x: Value, step: Value) !Value {
    return strideAxis(a, x, step, 2);
}

fn strideAxis(a: std.mem.Allocator, x: Value, step: Value, depth: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (step.tuple != null or step.shape.len != 0 or step.data.len != 1)
        return error.InvalidInput;
    const n = step.data[0];
    if (!std.math.isFinite(n) or n <= 0 or @trunc(n) != n or
        n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
    const amount: usize = @intFromFloat(n);
    if (x.shape.len < depth) return x;
    const axis = x.shape.len - depth;
    const size = x.shape[axis];
    const selected = size / amount + @intFromBool(size % amount != 0);
    const shape = try a.dupe(usize, x.shape);
    errdefer a.free(shape);
    shape[axis] = selected;
    var width: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| width = try std.math.mul(usize, width, dim);
    var cells: usize = 1;
    for (x.shape[0..axis]) |dim| cells = try std.math.mul(usize, cells, dim);
    const data = try a.alloc(f64, try std.math.mul(usize, cells, try std.math.mul(usize, selected, width)));
    for (0..cells) |cell| {
        for (0..selected) |i| {
            const source = (cell * size + i * amount) * width;
            const dest = (cell * selected + i) * width;
            @memcpy(data[dest..][0..width], x.data[source..][0..width]);
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Select the last row along axis -2 in each outer cell, removing that axis.
/// Scalars and vectors have no row axis and are returned unchanged.
pub fn @"last.row"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len < 2) return x;
    const axis = x.shape.len - 2;
    const rows = x.shape[axis];
    if (rows == 0) return error.InvalidInput;
    const width = x.shape[axis + 1];
    var cells: usize = 1;
    for (x.shape[0..axis]) |dim| cells = try std.math.mul(usize, cells, dim);
    const shape = try a.alloc(usize, x.shape.len - 1);
    errdefer a.free(shape);
    @memcpy(shape[0..axis], x.shape[0..axis]);
    shape[axis] = width;
    const data = try a.alloc(f64, try std.math.mul(usize, cells, width));
    for (0..cells) |cell| {
        const start = (cell * rows + rows - 1) * width;
        @memcpy(data[cell * width ..][0..width], x.data[start..][0..width]);
    }
    return .{ .data = data, .shape = shape };
}

/// Reverse the trailing axis of an array or the outermost elements of a tuple.
pub fn reverse(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple) |items| {
        const reversed = try a.dupe(Value, items);
        std.mem.reverse(Value, reversed);
        return .{ .tuple = reversed };
    }
    const data = try a.dupe(f64, x.data);
    const width = if (x.shape.len == 0) 1 else x.shape[x.shape.len - 1];
    if (width > 1) {
        var offset: usize = 0;
        while (offset < data.len) : (offset += width) {
            std.mem.reverse(f64, data[offset..][0..width]);
        }
    }
    return .{ .data = data, .shape = x.shape };
}

/// Reverse the cells along the axis preceding the selected component dimensions.
pub fn reverseComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    var cell_size: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    const data = try a.alloc(f64, x.data.len);
    const group_size = width * cell_size;
    var offset: usize = 0;
    while (offset < data.len) : (offset += group_size) {
        for (0..width) |i| {
            @memcpy(data[offset + i * cell_size ..][0..cell_size], x.data[offset + (width - 1 - i) * cell_size ..][0..cell_size]);
        }
    }
    return .{ .data = data, .shape = x.shape };
}

/// Whether every element of each trailing-axis vector is the same; scalars and
/// vectors of length 0 or 1 are all equal.
pub fn all_equal(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len == 0) return .{ .data = try a.dupe(f64, &.{1}) };
    return allEqualComponents(a, x, 0);
}

/// Whether the cells along the axis preceding the selected component dimensions
/// all match the first, as Uiua's match: NaNs are equal, as are signed zeros.
pub fn allEqualComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    var cell_size: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    var groups: usize = 1;
    for (x.shape[0..axis]) |dim| groups = try std.math.mul(usize, groups, dim);
    const data = try a.alloc(f64, groups);
    for (data, 0..) |*result, group| {
        const items = x.data[group * width * cell_size ..][0 .. width * cell_size];
        result.* = 1;
        if (width < 2) continue;
        for (cell_size..items.len) |i| {
            const l = items[i % cell_size];
            const r = items[i];
            if (l != r and !(std.math.isNan(l) and std.math.isNan(r))) {
                result.* = 0;
                break;
            }
        }
    }
    return .{ .data = data, .shape = try a.dupe(usize, x.shape[0..axis]) };
}

/// Number of leading-axis rows; scalars have one row.
pub fn length(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    const data = try a.alloc(f64, 1);
    data[0] = @floatFromInt(if (x.shape.len == 0) @as(usize, 1) else x.shape[0]);
    return .{ .data = data };
}

/// Count occurrences of scalar y among the elements of array x.
pub fn count(a: std.mem.Allocator, x: Value, y: Value) !Value {
    if (x.tuple != null or y.tuple != null or y.shape.len != 0 or y.data.len != 1)
        return error.InvalidInput;
    var occurrences: usize = 0;
    for (x.data) |item| {
        if (item == y.data[0]) occurrences += 1;
    }
    return .{ .data = try a.dupe(f64, &.{@floatFromInt(occurrences)}) };
}

/// Parse a scalar character or character vector as a number.
pub fn parse(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null or x.shape.len > 1) return error.InvalidInput;
    const bytes = try a.alloc(u8, try std.math.mul(usize, x.data.len, 4));
    defer a.free(bytes);
    var len: usize = 0;
    for (x.data) |value| {
        if (!std.math.isFinite(value) or value < 0 or value > 0x10ffff or
            @trunc(value) != value) return error.InvalidInput;
        const codepoint: u21 = @intFromFloat(value);
        len += std.unicode.utf8Encode(codepoint, bytes[len..]) catch return error.InvalidInput;
    }
    const number = std.fmt.parseFloat(f64, bytes[0..len]) catch return error.InvalidInput;
    return .{ .data = try a.dupe(f64, &.{number}) };
}

/// Extract contiguous runs of ASCII digits along the trailing axis, skipping empty rows.
/// A '-' directly before a run of digits makes it negative.
pub fn ints(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return extractIntegers(a, x, true, "ints");
}

/// As ints, but every number is non-negative: a '-' is a separator.
pub fn nats(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return extractIntegers(a, x, false, "nats");
}

fn extractIntegers(a: std.mem.Allocator, x: Value, signed: bool, name: []const u8) !Value {
    if (x.tuple != null) return error.InvalidInput;
    if (x.shape.len <= 1) return @import("axis_monomorphic.zig").extractNumbers(a, x, false, true, signed);
    const cell_width = x.shape[x.shape.len - 1];
    var cells: usize = 1;
    for (x.shape[0 .. x.shape.len - 1]) |dim| cells = try std.math.mul(usize, cells, dim);
    var numbers: std.ArrayList(f64) = .empty;
    defer numbers.deinit(a);
    var width: ?usize = null;
    var rows: usize = 0;
    var first_row: usize = 0;
    for (0..cells) |i| {
        const row = try @import("axis_monomorphic.zig").extractNumbers(a, .{
            .data = x.data[i * cell_width ..][0..cell_width],
            .shape = &.{cell_width},
        }, false, true, signed);
        defer a.free(row.data);
        defer a.free(row.shape);
        if (row.data.len == 0) continue;
        if (width) |expected| {
            if (row.data.len != expected) return @import("../runtime.zig").shapeMismatchIndexed(name, &.{
                .{ .data = numbers.items[0..expected], .shape = &.{expected} }, row,
            }, &.{ first_row, i });
        } else {
            width = row.data.len;
            first_row = i;
        }
        try numbers.appendSlice(a, row.data);
        rows += 1;
    }
    const shape = if (rows == cells)
        try a.dupe(usize, x.shape)
    else
        try a.dupe(usize, &.{ rows, width orelse 0 });
    errdefer a.free(shape);
    shape[shape.len - 1] = width orelse 0;
    return .{ .data = try numbers.toOwnedSlice(a), .shape = shape };
}

/// Split tuple elements, or the items along the axis preceding the selected component
/// dimensions, at an integer index; negative indices count from the end.
fn splitAt(a: std.mem.Allocator, x: Value, index: Value, dimensions: usize) !Value {
    if ((x.tuple == null and x.shape.len == 0) or index.tuple != null or
        index.shape.len != 0 or index.data.len != 1) return error.InvalidInput;
    if (x.tuple == null and dimensions >= x.shape.len) return error.InvalidAxis;
    const row_count = index.data[0];
    if (!std.math.isFinite(row_count) or @trunc(row_count) != row_count) return error.InvalidInput;
    const axis = if (x.tuple != null) 0 else x.shape.len - dimensions - 1;
    const item_count = if (x.tuple) |items| items.len else x.shape[axis];
    if (@abs(row_count) > @as(f64, @floatFromInt(item_count))) return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ x, index });
    const amount: usize = @intFromFloat(@abs(row_count));
    const split_index = if (row_count < 0) item_count - amount else amount;
    if (x.tuple) |items| {
        return .{ .tuple = try a.dupe(Value, &.{
            .{ .tuple = items[0..split_index] },
            .{ .tuple = items[split_index..] },
        }) };
    }
    var cell_size: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    var frames: usize = 1;
    for (x.shape[0..axis]) |dim| frames = try std.math.mul(usize, frames, dim);
    const left_shape = try a.dupe(usize, x.shape);
    const right_shape = try a.dupe(usize, x.shape);
    left_shape[axis] = split_index;
    right_shape[axis] -= split_index;
    const left_width = split_index * cell_size;
    const right_width = (item_count - split_index) * cell_size;
    const values = try a.alloc(Value, 2);
    if (frames == 1) {
        values[0] = .{ .data = x.data[0..left_width], .shape = left_shape };
        values[1] = .{ .data = x.data[left_width..], .shape = right_shape };
        return .{ .tuple = values };
    }
    const left = try a.alloc(f64, frames * left_width);
    const right = try a.alloc(f64, frames * right_width);
    for (0..frames) |i| {
        const start = i * item_count * cell_size;
        @memcpy(left[i * left_width ..][0..left_width], x.data[start..][0..left_width]);
        @memcpy(right[i * right_width ..][0..right_width], x.data[start + left_width ..][0..right_width]);
    }
    values[0] = .{ .data = left, .shape = left_shape };
    values[1] = .{ .data = right, .shape = right_shape };
    return .{ .tuple = values };
}

/// Split off the first element of each trailing vector.
pub fn uncons(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return unconsComponents(a, x, 0);
}

pub fn unconsComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    return splitComponents(a, x, dimensions, false, true);
}

pub fn unsnocComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    return splitComponents(a, x, dimensions, true, true);
}

/// Like unconsComponents, but both parts keep the split axis: the first has length 1.
pub fn unjoinComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    return splitComponents(a, x, dimensions, false, false);
}

fn splitComponents(a: std.mem.Allocator, x: Value, dimensions: usize, from_end: bool, squeeze: bool) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    if (width == 0) return error.EmptyArray;
    const cell_shape = x.shape[axis + 1 ..];
    var cell_size: usize = 1;
    for (cell_shape) |dim| cell_size *= dim;
    var frames: usize = 1;
    for (x.shape[0..axis]) |dim| frames *= dim;
    const shape = try std.mem.concat(a, usize, &.{ x.shape[0..axis], cell_shape });
    const data = try a.alloc(f64, frames * cell_size);
    const rest = try a.alloc(f64, frames * (width - 1) * cell_size);
    for (0..frames) |i| {
        const start = i * width * cell_size;
        @memcpy(data[i * cell_size ..][0..cell_size], x.data[start + (if (from_end) (width - 1) * cell_size else 0) ..][0..cell_size]);
        @memcpy(rest[i * (width - 1) * cell_size ..][0 .. (width - 1) * cell_size], x.data[start + (if (from_end) 0 else cell_size) ..][0 .. (width - 1) * cell_size]);
    }
    // A pair splits into two cells of the same shape: squeeze the singleton remainder axis.
    const rest_shape = if (squeeze and width == 2) shape else blk: {
        const s = try a.dupe(usize, x.shape);
        s[axis] -= 1;
        break :blk s;
    };
    const item_shape = if (squeeze) shape else blk: {
        const s = try a.dupe(usize, x.shape);
        s[axis] = 1;
        break :blk s;
    };
    const item: Value = .{ .data = data, .shape = item_shape };
    const remainder: Value = .{ .data = rest, .shape = rest_shape };
    return .{ .tuple = try a.dupe(Value, if (from_end) &.{ remainder, item } else &.{ item, remainder }) };
}

/// Take elements of each trailing vector, or tuple elements, from the front,
/// or from the back for a negative count.
pub fn take(a: std.mem.Allocator, x: Value, count_: Value) !Value {
    return takeComponents(a, x, count_, 0);
}

/// Drop elements of each trailing vector, or tuple elements, from the front,
/// or from the back for a negative count.
pub fn drop(a: std.mem.Allocator, x: Value, count_: Value) !Value {
    return dropComponents(a, x, count_, 0);
}

/// Take components of the given rank along the axis before them.
pub fn takeComponents(a: std.mem.Allocator, x: Value, count_: Value, dimensions: usize) !Value {
    const parts = try splitAt(a, x, count_, dimensions);
    return parts.tuple.?[if (count_.data[0] < 0) @as(usize, 1) else 0];
}

/// Drop components of the given rank along the axis before them.
pub fn dropComponents(a: std.mem.Allocator, x: Value, count_: Value, dimensions: usize) !Value {
    const parts = try splitAt(a, x, count_, dimensions);
    return parts.tuple.?[if (count_.data[0] < 0) @as(usize, 0) else 1];
}

/// Whether each needle scalar is in each trailing vector by default.
pub fn memberof(a: std.mem.Allocator, haystack: Value, needle: Value) !Value {
    return memberofComponents(a, haystack, needle, 0);
}

/// Items are components of the given rank along the axis before them. Each
/// needle item gives 1 if it is among the haystack items, else 0. The result
/// shape is the haystack frame followed by the needle frame.
pub fn memberofComponents(a: std.mem.Allocator, haystack: Value, needle: Value, dimensions: usize) !Value {
    if (haystack.tuple != null or needle.tuple != null) return error.InvalidInput;
    if (haystack.shape.len < dimensions) return error.InvalidAxis;
    const item_shape = haystack.shape[haystack.shape.len - dimensions ..];
    // A haystack of exactly component rank is a single item.
    const has_axis = haystack.shape.len > dimensions;
    const frame = if (has_axis) haystack.shape[0 .. haystack.shape.len - dimensions - 1] else &.{};
    const items = if (has_axis) haystack.shape[frame.len] else 1;
    if (needle.shape.len < dimensions or !std.mem.endsWith(usize, needle.shape, item_shape))
        return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ haystack, needle });
    const needle_frame = needle.shape[0 .. needle.shape.len - dimensions];
    var item_size: usize = 1;
    for (item_shape) |dim| item_size = try std.math.mul(usize, item_size, dim);
    var frame_count: usize = 1;
    for (frame) |dim| frame_count = try std.math.mul(usize, frame_count, dim);
    var needles: usize = 1;
    for (needle_frame) |dim| needles = try std.math.mul(usize, needles, dim);
    const shape = try std.mem.concat(a, usize, &.{ frame, needle_frame });
    const data = try a.alloc(f64, try std.math.mul(usize, frame_count, needles));
    const block_size = try std.math.mul(usize, items, item_size);
    for (0..frame_count) |f| {
        const block = haystack.data[f * block_size ..][0..block_size];
        for (0..needles) |n| {
            const wanted = needle.data[n * item_size ..][0..item_size];
            const result = &data[f * needles + n];
            result.* = 0;
            for (0..items) |j| {
                const candidate = block[j * item_size ..][0..item_size];
                for (candidate, wanted) |x, y| {
                    if (x != y and !(std.math.isNan(x) and std.math.isNan(y))) break;
                } else {
                    result.* = 1;
                    break;
                }
            }
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Search each trailing vector by default.
pub fn indexin(a: std.mem.Allocator, haystack: Value, needle: Value) !Value {
    return indexinComponents(a, haystack, needle, 1);
}

/// Search selected components; matrix coordinates list the innermost axis first.
/// A tuple haystack is searched for whole elements, whatever the component.
pub fn indexinComponents(a: std.mem.Allocator, haystack: Value, needle: Value, dimensions: usize) !Value {
    if (haystack.tuple) |items| return indexinTuple(a, items, needle);
    if (needle.tuple != null) return error.InvalidInput;
    if (dimensions == 0) return error.InvalidAxis;
    if (haystack.shape.len <= dimensions) return indexinCell(a, haystack, needle);
    const frame = haystack.shape[0 .. haystack.shape.len - dimensions];
    const cell_shape = haystack.shape[frame.len..];
    var cells: usize = 1;
    for (frame) |dim| cells = try std.math.mul(usize, cells, dim);
    var size: usize = 1;
    for (cell_shape) |dim| size = try std.math.mul(usize, size, dim);
    // A prototype preserves the result shape even when the outer frame is empty.
    const prototype = if (cells == 0) blk: {
        const buffer = try a.alloc(f64, size);
        @memset(buffer, 0);
        break :blk buffer;
    } else haystack.data[0..size];
    defer if (cells == 0) a.free(prototype);
    const first = try indexinCell(a, .{ .data = prototype, .shape = cell_shape }, needle);
    defer a.free(first.data);
    defer a.free(first.shape);
    const shape = try std.mem.concat(a, usize, &.{ frame, first.shape });
    const data = try a.alloc(f64, try std.math.mul(usize, cells, first.data.len));
    if (cells > 0) @memcpy(data[0..first.data.len], first.data);
    for (1..@max(1, cells)) |i| {
        const result = try indexinCell(a, .{ .data = haystack.data[i * size ..][0..size], .shape = cell_shape }, needle);
        defer a.free(result.data);
        defer a.free(result.shape);
        @memcpy(data[i * first.data.len ..][0..first.data.len], result.data);
    }
    return .{ .data = data, .shape = shape };
}

/// The index of the first tuple element equal to the needle, or the tuple
/// length when absent. A tuple needle gives a vector, one index per element.
fn indexinTuple(a: std.mem.Allocator, items: []const Value, needle: Value) !Value {
    const needles: []const Value = if (needle.tuple) |wanted| wanted else &.{needle};
    const data = try a.alloc(f64, needles.len);
    for (needles, data) |wanted, *result| {
        result.* = @floatFromInt(items.len);
        for (items, 0..) |item, i| if ((ValueContext{}).eql(item, wanted)) {
            result.* = @floatFromInt(i);
            break;
        };
    }
    return .{ .data = data, .shape = if (needle.tuple != null) try a.dupe(usize, &.{needles.len}) else &.{} };
}

fn indexinCell(a: std.mem.Allocator, haystack: Value, needle: Value) !Value {
    const rank = haystack.shape.len;
    if (rank <= 1) return indexinRows(a, haystack, needle);
    const shape = try std.mem.concat(a, usize, &.{ needle.shape, &.{rank} });
    const data = try a.alloc(f64, try std.math.mul(usize, needle.data.len, rank));
    for (needle.data, 0..) |wanted, i| {
        const coordinates = data[i * rank ..][0..rank];
        var found: ?usize = null;
        for (haystack.data, 0..) |candidate, j| {
            if (candidate == wanted or (std.math.isNan(candidate) and std.math.isNan(wanted))) {
                found = j;
                break;
            }
        }
        if (found) |index| {
            var remaining = index;
            for (coordinates, 0..) |*coordinate, axis| {
                const width = haystack.shape[rank - axis - 1];
                coordinate.* = @floatFromInt(remaining % width);
                remaining /= width;
            }
        } else {
            for (coordinates, 0..) |*coordinate, axis|
                coordinate.* = @floatFromInt(haystack.shape[rank - axis - 1]);
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Uiua indexin: find each needle row in the haystack (the first argument).
/// Missing rows return the haystack's row count; duplicate rows use the first index.
fn indexinRows(a: std.mem.Allocator, haystack: Value, needle: Value) !Value {
    if (haystack.tuple != null or needle.tuple != null) return error.InvalidInput;
    const hay_rows = if (haystack.shape.len == 0) 1 else haystack.shape[0];
    const needle_rows = if (needle.shape.len == 0) 1 else needle.shape[0];
    if (needle.shape.len == haystack.shape.len or needle.shape.len + 1 == haystack.shape.len) {
        const same_rank = needle.shape.len == haystack.shape.len;
        const shape = if (same_rank) needle.shape[0..@min(1, needle.shape.len)] else &.{};
        const data = try a.alloc(f64, if (same_rank) needle_rows else 1);
        const hay_width = rowWidth(haystack);
        const needle_width = if (same_rank) rowWidth(needle) else needle.data.len;
        for (data, 0..) |*result, i| {
            result.* = @floatFromInt(hay_rows);
            if (!same_rank and !std.mem.endsWith(usize, haystack.shape, needle.shape)) continue;
            const wanted = needle.data[i * needle_width ..][0..needle_width];
            for (0..hay_rows) |j| {
                const candidate = haystack.data[j * hay_width ..][0..hay_width];
                if (candidate.len != wanted.len) continue;
                for (candidate, wanted) |x, y| {
                    if (x != y and !(std.math.isNan(x) and std.math.isNan(y))) break;
                } else {
                    result.* = @floatFromInt(j);
                    break;
                }
            }
        }
        return .{ .data = data, .shape = try a.dupe(usize, shape) };
    }
    const recurse_needle = needle.shape.len > haystack.shape.len;
    if (recurse_needle and needle_rows == 0) return .{ .data = try a.dupe(f64, needle.data), .shape = try a.dupe(usize, needle.shape) };
    if (!recurse_needle and !std.mem.endsWith(usize, haystack.shape, needle.shape)) {
        const shape = haystack.shape[0 .. haystack.shape.len - needle.shape.len - 1];
        var item_count: usize = 1;
        for (shape) |dim| item_count = try std.math.mul(usize, item_count, dim);
        const data = try a.alloc(f64, item_count);
        @memset(data, @as(f64, @floatFromInt(hay_rows)));
        return .{ .data = data, .shape = try a.dupe(usize, shape) };
    }
    const source = if (recurse_needle) needle else haystack;
    const rows = source.shape[0];
    const width = rowWidth(source);
    var data: std.ArrayList(f64) = .empty;
    errdefer data.deinit(a);
    var shape: []const usize = &.{0};
    for (0..rows) |i| {
        const row: Value = .{ .data = source.data[i * width ..][0..width], .shape = source.shape[1..] };
        const result = if (recurse_needle) try indexinRows(a, haystack, row) else try indexinRows(a, row, needle);
        defer a.free(result.data);
        defer a.free(result.shape);
        if (i == 0) {
            const dimensions = try a.alloc(usize, result.shape.len + 1);
            dimensions[0] = rows;
            @memcpy(dimensions[1..], result.shape);
            shape = dimensions;
        }
        try data.appendSlice(a, result.data);
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = if (rows == 0) try a.dupe(usize, shape) else shape };
}

fn rowWidth(value: Value) usize {
    var width: usize = 1;
    for (value.shape[@min(1, value.shape.len)..]) |dim| width *= dim;
    return width;
}

/// Select array rows or tuple elements. Negative indices count from the end.
/// Scalar indices remove the selected array axis or unwrap a tuple element.
pub fn select(a: std.mem.Allocator, source: Value, indices: Value) !Value {
    if (indices.tuple != null) return error.InvalidInput;
    if (source.tuple) |items| {
        if (indices.shape.len == 0) {
            if (indices.data.len != 1) return error.InvalidInput;
            return items[try selectionIndex(indices.data[0], items.len)];
        }
        if (indices.shape.len != 1) return error.InvalidInput;
        const selected = try a.alloc(Value, indices.data.len);
        errdefer a.free(selected);
        for (indices.data, selected) |index, *item| item.* = items[try selectionIndex(index, items.len)];
        return .{ .tuple = selected };
    }
    const rows = if (source.shape.len == 0) 1 else source.shape[0];
    const width = rowWidth(source);
    const trailing = source.shape[@min(1, source.shape.len)..];
    const shape = try a.alloc(usize, indices.shape.len + trailing.len);
    errdefer a.free(shape);
    @memcpy(shape[0..indices.shape.len], indices.shape);
    @memcpy(shape[indices.shape.len..], trailing);
    const data = try a.alloc(f64, try std.math.mul(usize, indices.data.len, width));
    errdefer a.free(data);
    for (indices.data, 0..) |index, dest| {
        const row = try selectionIndex(index, rows);
        @memcpy(data[dest * width ..][0..width], source.data[row * width ..][0..width]);
    }
    return .{ .data = data, .shape = shape };
}

/// Select component items along the axis immediately before their dimensions.
/// A null component rank selects the leading axis. Bare select retains its
/// leading-axis convention for existing indexing and tuple destructuring.
pub fn selectComponents(a: std.mem.Allocator, source: Value, indices: Value, dimensions: ?usize) !Value {
    if (source.tuple != null) {
        if (dimensions != null and dimensions.? != 0) return error.InvalidAxis;
        return select(a, source, indices);
    }
    if (indices.tuple != null) return error.InvalidInput;
    if (source.shape.len == 0) {
        if (dimensions != null and dimensions.? != 0) return error.InvalidAxis;
        return select(a, source, indices);
    }
    const rank = dimensions orelse source.shape.len - 1;
    if (rank >= source.shape.len) return error.InvalidAxis;
    const axis = source.shape.len - rank - 1;
    const width = source.shape[axis];
    const cell_shape = source.shape[axis + 1 ..];
    var cell_size: usize = 1;
    for (cell_shape) |dim| cell_size *= dim;
    var frames: usize = 1;
    for (source.shape[0..axis]) |dim| frames *= dim;
    // Validate even when an empty outer frame means no data will be copied.
    for (indices.data) |index| _ = try selectionIndex(index, width);
    const shape = try std.mem.concat(a, usize, &.{ source.shape[0..axis], indices.shape, cell_shape });
    const data = try a.alloc(f64, frames * indices.data.len * cell_size);
    for (0..frames) |frame| {
        for (indices.data, 0..) |index, i| {
            const selected = try selectionIndex(index, width);
            @memcpy(data[(frame * indices.data.len + i) * cell_size ..][0..cell_size], source.data[(frame * width + selected) * cell_size ..][0..cell_size]);
        }
    }
    return .{ .data = data, .shape = shape };
}

fn selectionIndex(index: f64, size: usize) !usize {
    if (!std.math.isFinite(index) or @trunc(index) != index) return error.InvalidInput;
    const limit: f64 = @floatFromInt(size);
    if (index >= limit or index < -limit or @abs(index) >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.IndexOutOfBounds;
    const magnitude: usize = @intFromFloat(@abs(index));
    return if (index < 0) size - magnitude else magnitude;
}

/// Split a vector at every non-overlapping occurrence of a scalar or vector delimiter.
pub fn split(a: std.mem.Allocator, x: Value, delimiter: Value) !Value {
    return splitImpl(a, x, delimiter, false);
}

/// Split a vector only at the first occurrence of the delimiter.
pub fn @"split.first"(a: std.mem.Allocator, x: Value, delimiter: Value) !Value {
    return splitImpl(a, x, delimiter, true);
}

fn splitImpl(a: std.mem.Allocator, input: Value, delimiter: Value, first_only: bool) !Value {
    if (input.tuple != null or input.shape.len != 1 or delimiter.tuple != null or
        delimiter.shape.len > 1 or delimiter.data.len == 0 or
        (delimiter.shape.len == 0 and delimiter.data.len != 1)) return error.InvalidInput;
    // Ignore a single trailing newline so text input splits into rectangular lines.
    var x = input;
    if (!first_only and delimiter.shape.len == 0 and delimiter.data[0] == '\n' and
        x.data.len > 0 and x.data[x.data.len - 1] == '\n') x.data = x.data[0 .. x.data.len - 1];
    var pieces: std.ArrayList(Value) = .empty;
    defer pieces.deinit(a);
    errdefer for (pieces.items) |piece| a.free(piece.shape);
    var start: usize = 0;
    var cursor: usize = 0;
    while (delimiter.data.len <= x.data.len - cursor) {
        if (!std.mem.eql(f64, x.data[cursor..][0..delimiter.data.len], delimiter.data)) {
            cursor += 1;
            continue;
        }
        const shape = try a.dupe(usize, &.{cursor - start});
        errdefer a.free(shape);
        try pieces.append(a, .{ .data = x.data[start..cursor], .shape = shape });
        cursor += delimiter.data.len;
        start = cursor;
        if (first_only) break;
    }
    const final_shape = try a.dupe(usize, &.{x.data.len - start});
    pieces.append(a, .{ .data = x.data[start..], .shape = final_shape }) catch |err| {
        a.free(final_shape);
        return err;
    };
    const width = pieces.items[0].data.len;
    for (pieces.items) |piece| {
        if (piece.data.len != width) return .{ .tuple = try pieces.toOwnedSlice(a) };
    }
    const shape = try a.dupe(usize, &.{ pieces.items.len, width });
    errdefer a.free(shape);
    const data = try a.alloc(f64, try std.math.mul(usize, pieces.items.len, width));
    for (pieces.items, 0..) |piece, i| {
        @memcpy(data[i * width ..][0..width], piece.data);
        a.free(piece.shape);
    }
    return .{ .data = data, .shape = shape };
}

/// The inverse of `split`: join the pieces, a tuple's elements or an array's rows, with the delimiter between them.
pub fn antisplit(a: std.mem.Allocator, x: Value, delimiter: Value) !Value {
    if (delimiter.tuple != null or delimiter.shape.len > 1) return error.InvalidInput;
    const pieces: []const Value = if (x.tuple) |elements| elements else blk: {
        if (x.shape.len == 0) return error.InvalidInput;
        const row_count = x.shape[0];
        const width = if (row_count == 0) 0 else x.data.len / row_count;
        const rows = try a.alloc(Value, row_count);
        for (rows, 0..) |*row, i| row.* = .{ .data = x.data[i * width ..][0..width], .shape = x.shape[1..] };
        break :blk rows;
    };
    defer if (x.tuple == null) a.free(pieces);
    var data: std.ArrayList(f64) = .empty;
    errdefer data.deinit(a);
    for (pieces, 0..) |piece, i| {
        if (piece.tuple != null or piece.shape.len > 1) return error.InvalidInput;
        if (i > 0) try data.appendSlice(a, delimiter.data);
        try data.appendSlice(a, piece.data);
    }
    const shape = try a.dupe(usize, &.{data.items.len});
    errdefer a.free(shape);
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Indices that sort each trailing-axis vector in ascending order.
pub fn rise(a: std.mem.Allocator, value: Value, _: Value) !Value {
    return grade(a, value, false);
}

/// Indices that sort each trailing-axis vector in descending order.
pub fn fall(a: std.mem.Allocator, value: Value, _: Value) !Value {
    return grade(a, value, true);
}

fn grade(a: std.mem.Allocator, value: Value, descending: bool) !Value {
    if (value.tuple != null) return error.InvalidInput;
    const data = try a.alloc(f64, value.data.len);
    errdefer a.free(data);
    if (value.shape.len == 0) {
        data[0] = 0;
        return .{ .data = data, .shape = value.shape };
    }
    const width = value.shape[value.shape.len - 1];
    if (data.len == 0) return .{ .data = data, .shape = value.shape };
    const Context = struct {
        values: []const f64,
        descending: bool,

        fn lessThan(ctx: @This(), lhs: f64, rhs: f64) bool {
            const x = ctx.values[@intFromFloat(if (ctx.descending) rhs else lhs)];
            const y = ctx.values[@intFromFloat(if (ctx.descending) lhs else rhs)];
            // Uiua treats signed zeros as equal and orders NaNs after numbers.
            if (x < y) return true;
            if (x > y) return false;
            return !std.math.isNan(x) and std.math.isNan(y);
        }
    };
    var offset: usize = 0;
    while (offset < data.len) : (offset += width) {
        const indices = data[offset..][0..width];
        for (indices, 0..) |*index, i| index.* = @floatFromInt(i);
        // Preserve input index order for equal values in both directions.
        std.mem.sort(f64, indices, Context{ .values = value.data[offset..][0..width], .descending = descending }, Context.lessThan);
    }
    return .{ .data = data, .shape = value.shape };
}

/// Sort innermost vectors by default; components select trailing cell dimensions.
pub fn sort(a: std.mem.Allocator, value: Value, _: Value) !Value {
    if (value.tuple != null) return error.InvalidInput;
    if (value.shape.len == 0) return value;
    return sortComponents(a, value, 0);
}

pub fn sortComponents(a: std.mem.Allocator, value: Value, dimensions: usize) !Value {
    if (value.tuple != null) return error.InvalidInput;
    if (dimensions >= value.shape.len) return error.InvalidAxis;
    if (value.data.len == 0) return value;
    const axis = value.shape.len - dimensions - 1;
    const shape = value.shape[axis..];
    var size: usize = 1;
    for (shape) |dim| size *= dim;
    const data = try a.alloc(f64, value.data.len);
    var offset: usize = 0;
    while (offset < data.len) : (offset += size) {
        const input: Value = .{ .data = value.data[offset..][0..size], .shape = shape };
        const result = try lexisort(a, input, .{});
        @memcpy(data[offset..][0..size], result.data);
        if (result.data.ptr != input.data.ptr) a.free(result.data);
    }
    return .{ .data = data, .shape = value.shape };
}

/// Compare flattened arrays lexicographically, with greater first inputs returning -1.
pub fn compare(a: std.mem.Allocator, x: Value, y: Value) !Value {
    if (x.tuple != null or y.tuple != null) return error.InvalidInput;
    var result: f64 = 0;
    const common_len = @min(x.data.len, y.data.len);
    for (x.data[0..common_len], y.data[0..common_len]) |lhs, rhs| {
        if (lhs < rhs or (!std.math.isNan(lhs) and std.math.isNan(rhs))) {
            result = 1;
            break;
        }
        if (lhs > rhs or (std.math.isNan(lhs) and !std.math.isNan(rhs))) {
            result = -1;
            break;
        }
    }
    if (result == 0) result = if (x.data.len < y.data.len) 1 else if (x.data.len > y.data.len) -1 else 0;
    const data = try a.alloc(f64, 1);
    data[0] = result;
    return .{ .data = data };
}

/// Uiua sort: reorder leading-axis rows lexicographically, preserving their contents.
pub fn lexisort(a: std.mem.Allocator, value: Value, _: Value) !Value {
    if (value.tuple != null) return error.InvalidInput;
    if (value.shape.len == 0 or value.data.len == 0 or value.shape[0] < 2) return value;
    const width = value.data.len / value.shape[0];
    const indices = try a.alloc(usize, value.shape[0]);
    defer a.free(indices);
    for (indices, 0..) |*index, i| index.* = i;
    const Context = struct {
        data: []const f64,
        width: usize,

        fn lessThan(ctx: @This(), lhs: usize, rhs: usize) bool {
            for (ctx.data[lhs * ctx.width ..][0..ctx.width], ctx.data[rhs * ctx.width ..][0..ctx.width]) |x, y| {
                // Uiua orders NaNs after numbers and treats signed zeros as equal.
                if (x < y) return true;
                if (x > y) return false;
                if (std.math.isNan(x) != std.math.isNan(y)) return std.math.isNan(y);
            }
            return false;
        }
    };
    std.mem.sort(usize, indices, Context{ .data = value.data, .width = width }, Context.lessThan);
    const data = try a.alloc(f64, value.data.len);
    for (indices, 0..) |source, dest| {
        @memcpy(data[dest * width ..][0..width], value.data[source * width ..][0..width]);
    }
    return .{ .data = data, .shape = value.shape };
}

/// Uiua keep on the trailing axis. Counts cycle when short and truncate when long.
/// Real scalar counts resample the axis; negative scalars also reverse it.
pub fn keepComponents(a: std.mem.Allocator, x: Value, counts: Value, dimensions: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    const indices = try a.alloc(f64, width);
    for (indices, 0..) |*index, i| index.* = @floatFromInt(i);
    const selected = try keep(a, .{ .data = indices, .shape = &.{width} }, counts);
    const new_width = selected.data.len;
    var outer: usize = 1;
    for (x.shape[0..axis]) |dim| outer *= dim;
    var cell_size: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| cell_size *= dim;
    const shape = try a.dupe(usize, x.shape);
    shape[axis] = new_width;
    const data = try a.alloc(f64, outer * new_width * cell_size);
    for (0..outer) |row| {
        for (selected.data, 0..) |index, j| {
            const source = (row * width + @as(usize, @intFromFloat(index))) * cell_size;
            const dest = (row * new_width + j) * cell_size;
            @memcpy(data[dest..][0..cell_size], x.data[source..][0..cell_size]);
        }
    }
    return .{ .data = data, .shape = shape };
}

pub fn keep(a: std.mem.Allocator, x: Value, counts: Value) !Value {
    if (x.tuple != null or counts.tuple != null) return error.InvalidInput;
    const scalar = counts.shape.len == 0;
    const source_shape: []const usize = if (x.shape.len == 0) &.{1} else x.shape;
    const width = source_shape[source_shape.len - 1];
    if (!scalar and width > 0 and counts.data.len == 0) return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ x, counts });
    for (counts.data) |n| {
        if (!std.math.isFinite(n) or (!scalar and @trunc(n) != n)) return error.InvalidInput;
    }
    var new_width: usize = 0;
    if (scalar) {
        new_width = try keepSize(@round(@abs(counts.data[0]) * @as(f64, @floatFromInt(width))));
    } else {
        for (0..width) |i| {
            new_width = try std.math.add(usize, new_width, try keepSize(@max(0, counts.data[i % counts.data.len])));
        }
    }
    var outer: usize = 1;
    for (source_shape[0 .. source_shape.len - 1]) |dim| outer = try std.math.mul(usize, outer, dim);
    const shape = try a.dupe(usize, source_shape);
    shape[shape.len - 1] = new_width;
    const data = try a.alloc(f64, try std.math.mul(usize, outer, new_width));
    for (0..outer) |row| {
        if (scalar) {
            const delta = @as(f64, @floatFromInt(width)) / @as(f64, @floatFromInt(new_width));
            for (0..new_width) |j| {
                const k = if (counts.data[0] < 0) new_width - 1 - j else j;
                const t = @as(f64, @floatFromInt(k)) * delta;
                const fraction = t - @floor(t);
                const index: usize = if (counts.data[0] >= 1 and @trunc(counts.data[0]) == counts.data[0])
                    j / try keepSize(counts.data[0])
                else
                    @intFromFloat(if (fraction <= std.math.floatEps(f64) or fraction >= 1 - std.math.floatEps(f64)) @round(t) else @floor(t));
                data[row * new_width + j] = x.data[row * width + @min(index, width - 1)];
            }
        } else {
            var dest = row * new_width;
            for (0..width) |i| {
                const item_count = try keepSize(@max(0, counts.data[i % counts.data.len]));
                @memset(data[dest..][0..item_count], x.data[row * width + i]);
                dest += item_count;
            }
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Uiua un keep: collapse runs of equal adjacent items into (items, counts), the argument order of keep.
pub fn unkeep(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len == 0) return error.InvalidInput;
    return unkeepComponents(a, x, 0);
}

/// Inverse of keepComponents: an item is every cell at one position along the axis,
/// so `keep` of the returned counts rebuilds the array.
/// Pair rank-`dimensions` components of `x` and `y` along a new axis of length 2 placed before them.
/// The components must have the same shape; the frames around them broadcast like numpy.
pub fn coupleComponents(a: std.mem.Allocator, x: Value, y: Value, dimensions: usize) !Value {
    if (x.tuple != null or y.tuple != null) return error.ExpectedArray;
    if (x.shape.len < dimensions or y.shape.len < dimensions) return error.InvalidAxis;
    const x_frame = x.shape[0 .. x.shape.len - dimensions];
    const y_frame = y.shape[0 .. y.shape.len - dimensions];
    const cell = x.shape[x_frame.len..];
    if (!std.mem.eql(usize, cell, y.shape[y_frame.len..])) return @import("../runtime.zig").shapeMismatch("couple", &.{ x, y });
    var cell_size: usize = 1;
    for (cell) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    // Broadcast the frames as arrays of component indices, then copy the components they name.
    const x_indices = try a.alloc(f64, if (cell_size == 0) frameSize(x_frame) else x.data.len / cell_size);
    defer a.free(x_indices);
    const y_indices = try a.alloc(f64, if (cell_size == 0) frameSize(y_frame) else y.data.len / cell_size);
    defer a.free(y_indices);
    for (x_indices, 0..) |*index, i| index.* = @floatFromInt(i);
    for (y_indices, 0..) |*index, i| index.* = @floatFromInt(i);
    const pairs = try @import("../primitives.zig").lookup("couple").?(a, .{ .data = x_indices, .shape = x_frame }, .{ .data = y_indices, .shape = y_frame });
    const data = try a.alloc(f64, try std.math.mul(usize, pairs.data.len, cell_size));
    for (pairs.data, 0..) |index, i| {
        const source = if (i % 2 == 0) x.data else y.data;
        const start = @as(usize, @intFromFloat(index)) * cell_size;
        @memcpy(data[i * cell_size ..][0..cell_size], source[start..][0..cell_size]);
    }
    return .{ .data = data, .shape = try std.mem.concat(a, usize, &.{ pairs.shape, cell }) };
}

/// `reshape.vec,[2 2]`: reshape the trailing `dimensions` axes of `x` to `new_shape`, keeping the
/// leading axes. Exact only: the trailing axes must hold as many elements as `new_shape`.
pub fn reshapeComponents(a: std.mem.Allocator, x: Value, new_shape: Value, dimensions: usize) !Value {
    if (x.tuple != null or new_shape.tuple != null) return error.ExpectedArray;
    if (new_shape.shape.len > 1) return error.InvalidInput;
    if (x.shape.len < dimensions) return error.InvalidAxis;
    const frame = x.shape[0 .. x.shape.len - dimensions];
    var old_count: usize = 1;
    for (x.shape[frame.len..]) |dim| old_count *= dim;
    const shape = try a.alloc(usize, frame.len + new_shape.data.len);
    @memcpy(shape[0..frame.len], frame);
    var new_count: usize = 1;
    for (new_shape.data, shape[frame.len..]) |n, *dim| {
        if (std.math.isNan(n) or @trunc(n) != n or n < 0 or n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
        dim.* = @intFromFloat(n);
        new_count = try std.math.mul(usize, new_count, dim.*);
    }
    if (new_count != old_count) return @import("../runtime.zig").shapeMismatch("reshape", &.{ x, new_shape });
    return .{ .data = x.data, .shape = shape };
}

/// `join`: concatenate arrays of equal rank along their last axis, broadcasting the frames before it:
/// `[1 2] [3 4] |> join` is `[1 2 3 4]` and `[1_2 3_4] [5_6 7_8] |> join` is `[1_2_5_6 3_4_7_8]`.
pub fn join(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return joinComponents(a, x, y, 0);
}

/// `join.vec`, `join.mat`: concatenate arrays of equal rank along the axis before their
/// rank-`dimensions` components: `[1_2 5_6] [3_4] |> join.vec` is `[1_2 5_6 3_4]`.
pub fn joinComponents(a: std.mem.Allocator, x: Value, y: Value, dimensions: usize) !Value {
    if (x.tuple != null or y.tuple != null) return error.ExpectedArray;
    if (x.shape.len != y.shape.len) return @import("../runtime.zig").shapeMismatch("join", &.{ x, y });
    if (x.shape.len <= dimensions) return error.InvalidAxis;
    return concatenate(a, x, y, dimensions, "join");
}

/// `adjoin`: add the lower-rank argument as one more component of the other, along its leading axis:
/// `[1 2 3] 4 |> adjoin` is `[1 2 3 4]` and `[1_2] [3 4] |> adjoin` is `[1_2 3_4]`. The ranks differ by one,
/// or one argument is a scalar, which repeats to fill a component: `[1_2] 0 |> adjoin` is `[1_2 0_0]`.
pub fn adjoin(a: std.mem.Allocator, x: Value, y: Value) !Value {
    if (x.tuple != null or y.tuple != null) return error.ExpectedArray;
    const low = @min(x.shape.len, y.shape.len);
    const high = @max(x.shape.len, y.shape.len);
    if (high == 0 or (low != 0 and high != low + 1)) return @import("../runtime.zig").shapeMismatch("adjoin", &.{ x, y });
    return concatenate(a, x, y, high - 1, "adjoin");
}

/// `adjoin.vec`, `adjoin.mat`: add the argument of rank `dimensions` or less as one more component
/// along the axis before the rank-`dimensions` components of the other, whose frame it broadcasts over:
/// `[1_2 3_4] [5 6] |> adjoin.vec` is `[1_2 3_4 5_6]`, and a lower rank repeats to fill a component.
pub fn adjoinComponents(a: std.mem.Allocator, x: Value, y: Value, dimensions: usize) !Value {
    if (x.tuple != null or y.tuple != null) return error.ExpectedArray;
    if (@min(x.shape.len, y.shape.len) > dimensions or @max(x.shape.len, y.shape.len) <= dimensions) return error.InvalidAxis;
    return concatenate(a, x, y, dimensions, "adjoin");
}

/// Concatenate rank-`dimensions` components of `x` and `y` along the axis before them.
/// An argument of rank `dimensions` is a single component, and one of lower rank repeats cyclically
/// to fill a component; the frames around that axis broadcast like numpy.
fn concatenate(a: std.mem.Allocator, x_: Value, y_: Value, dimensions: usize, name: []const u8) !Value {
    const x = if (x_.shape.len < dimensions) try extendToComponent(a, x_, y_, dimensions, name) else x_;
    const y = if (y_.shape.len < dimensions) try extendToComponent(a, y_, x_, dimensions, name) else y_;
    const cell = x.shape[x.shape.len - dimensions ..];
    if (!std.mem.eql(usize, cell, y.shape[y.shape.len - dimensions ..])) return @import("../runtime.zig").shapeMismatch(name, &.{ x, y });
    const Side = struct {
        frame: []const usize,
        count: usize,
        fn of(v: Value, d: usize) @This() {
            if (v.shape.len == d) return .{ .frame = &.{}, .count = 1 };
            return .{ .frame = v.shape[0 .. v.shape.len - d - 1], .count = v.shape[v.shape.len - d - 1] };
        }
    };
    const xs = Side.of(x, dimensions);
    const ys = Side.of(y, dimensions);
    for (0..@min(xs.frame.len, ys.frame.len)) |i| {
        const xd = xs.frame[xs.frame.len - 1 - i];
        const yd = ys.frame[ys.frame.len - 1 - i];
        if (xd != yd and xd != 1 and yd != 1) return @import("../runtime.zig").shapeMismatch(name, &.{ x, y });
    }
    var cell_size: usize = 1;
    for (cell) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    const x_block = try std.math.mul(usize, xs.count, cell_size);
    const y_block = try std.math.mul(usize, ys.count, cell_size);
    // Broadcast the frames as arrays of block indices, then copy the blocks they name.
    const x_indices = try a.alloc(f64, frameSize(xs.frame));
    defer a.free(x_indices);
    const y_indices = try a.alloc(f64, frameSize(ys.frame));
    defer a.free(y_indices);
    for (x_indices, 0..) |*index, i| index.* = @floatFromInt(i);
    for (y_indices, 0..) |*index, i| index.* = @floatFromInt(i);
    const pairs = try @import("../primitives.zig").lookup("couple").?(a, .{ .data = x_indices, .shape = xs.frame }, .{ .data = y_indices, .shape = ys.frame });
    const frames = pairs.data.len / 2;
    const block = x_block + y_block;
    const data = try a.alloc(f64, try std.math.mul(usize, frames, block));
    for (0..frames) |i| {
        const xi: usize = @intFromFloat(pairs.data[2 * i]);
        const yi: usize = @intFromFloat(pairs.data[2 * i + 1]);
        @memcpy(data[i * block ..][0..x_block], x.data[xi * x_block ..][0..x_block]);
        @memcpy(data[i * block + x_block ..][0..y_block], y.data[yi * y_block ..][0..y_block]);
    }
    const joined = [_]usize{xs.count + ys.count};
    return .{ .data = data, .shape = try std.mem.concat(a, usize, &.{ pairs.shape[0 .. pairs.shape.len - 1], &joined, cell }) };
}

/// Invert each trailing 2x2 or 3x3 matrix of `x` (`inv.mat`); a singular matrix gives infinities or NaNs.
pub fn invComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions != 2 or x.shape.len < 2) return error.InvalidAxis;
    const n = x.shape[x.shape.len - 1];
    if (n != x.shape[x.shape.len - 2] or (n != 2 and n != 3)) return @import("../runtime.zig").shapeMismatch("inv.mat", &.{x});
    const data = try a.alloc(f64, x.data.len);
    var offset: usize = 0;
    while (offset < data.len) : (offset += n * n) {
        const m = x.data[offset..][0 .. n * n];
        const out = data[offset..][0 .. n * n];
        if (n == 2) {
            const det = m[0] * m[3] - m[1] * m[2];
            out[0] = m[3] / det;
            out[1] = (0 - m[1]) / det;
            out[2] = (0 - m[2]) / det;
            out[3] = m[0] / det;
        } else {
            // The adjugate (transposed cofactors) divided by the determinant.
            var adj: [9]f64 = undefined;
            for (0..3) |i| for (0..3) |j| {
                const r0 = (j + 1) % 3;
                const r1 = (j + 2) % 3;
                const c0 = (i + 1) % 3;
                const c1 = (i + 2) % 3;
                adj[i * 3 + j] = m[r0 * 3 + c0] * m[r1 * 3 + c1] - m[r0 * 3 + c1] * m[r1 * 3 + c0];
            };
            const det = m[0] * adj[0] + m[1] * adj[3] + m[2] * adj[6];
            for (out, adj) |*o, v| o.* = v / det;
        }
    }
    return .{ .data = data, .shape = try a.dupe(usize, x.shape) };
}

/// The Moore–Penrose pseudoinverse of each trailing m×n matrix of `x`, an n×m matrix.
/// Singular values at most max(m, n)·ε·σ_max count as zero, as in MATLAB's `pinv`.
pub fn pseudoinverse(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len < 2) return @import("../runtime.zig").shapeMismatch("pseudoinverse", &.{x});
    const m = x.shape[x.shape.len - 2];
    const n = x.shape[x.shape.len - 1];
    const shape = try a.dupe(usize, x.shape);
    shape[shape.len - 2] = n;
    shape[shape.len - 1] = m;
    const data = try a.alloc(f64, x.data.len);
    const size = m * n;
    if (size == 0) return .{ .data = data, .shape = shape };
    // Work on the tall orientation: pinv(Aᵀ) = pinv(A)ᵀ, so a wide matrix is transposed going in and coming out.
    const wide = n > m;
    const rows = @max(m, n);
    const cols = @min(m, n);
    const scratch = try a.alloc(f64, size + cols * cols + cols);
    defer a.free(scratch);
    const w = scratch[0..size]; // rows×cols, its columns rotated to be orthogonal: W = A·V = U·Σ
    const v = scratch[size..][0 .. cols * cols]; // cols×cols, the accumulated rotations
    const squares = scratch[size + cols * cols ..][0..cols]; // σⱼ²
    var offset: usize = 0;
    while (offset < data.len) : (offset += size) {
        const matrix = x.data[offset..][0..size];
        for (0..rows) |i| for (0..cols) |j| {
            w[i * cols + j] = if (wide) matrix[j * n + i] else matrix[i * n + j];
        };
        @memset(v, 0);
        for (0..cols) |j| v[j * cols + j] = 1;
        // One-sided (Hestenes) Jacobi SVD: rotate pairs of columns until all are orthogonal.
        var sweep: usize = 0;
        while (sweep < 100) : (sweep += 1) {
            var rotated = false;
            for (0..cols) |p| for (p + 1..cols) |q| {
                var alpha: f64 = 0;
                var beta: f64 = 0;
                var gamma: f64 = 0;
                for (0..rows) |i| {
                    const wp = w[i * cols + p];
                    const wq = w[i * cols + q];
                    alpha += wp * wp;
                    beta += wq * wq;
                    gamma += wp * wq;
                }
                if (gamma == 0 or @abs(gamma) <= std.math.floatEps(f64) * @sqrt(alpha) * @sqrt(beta)) continue;
                rotated = true;
                const zeta = (beta - alpha) / (2 * gamma);
                const t = std.math.copysign(@as(f64, 1), zeta) / (@abs(zeta) + std.math.hypot(@as(f64, 1), zeta));
                const c = 1 / @sqrt(1 + t * t);
                const s = c * t;
                for (0..rows) |i| {
                    const wp = w[i * cols + p];
                    const wq = w[i * cols + q];
                    w[i * cols + p] = c * wp - s * wq;
                    w[i * cols + q] = s * wp + c * wq;
                }
                for (0..cols) |i| {
                    const vp = v[i * cols + p];
                    const vq = v[i * cols + q];
                    v[i * cols + p] = c * vp - s * vq;
                    v[i * cols + q] = s * vp + c * vq;
                }
            };
            if (!rotated) break;
        }
        var largest: f64 = 0;
        for (squares, 0..) |*square, j| {
            square.* = 0;
            for (0..rows) |i| square.* += w[i * cols + j] * w[i * cols + j];
            largest = @max(largest, square.*);
        }
        const tolerance = @as(f64, @floatFromInt(rows)) * std.math.floatEps(f64) * @sqrt(largest);
        // A⁺ = V·Σ⁺·Uᵀ = V·Σ⁻²·Wᵀ over the singular values above the tolerance.
        const out = data[offset..][0..size];
        for (0..cols) |i| for (0..rows) |k| {
            var sum: f64 = 0;
            for (0..cols) |j| {
                if (@sqrt(squares[j]) > tolerance) sum += v[i * cols + j] * w[k * cols + j] / squares[j];
            }
            if (wide) out[k * m + i] = sum else out[i * m + k] = sum;
        };
    }
    return .{ .data = data, .shape = shape };
}

/// Repeat the lower-rank `v` cyclically to one rank-`dimensions` component of `other`.
fn extendToComponent(a: std.mem.Allocator, v: Value, other: Value, dimensions: usize, name: []const u8) !Value {
    const cell = other.shape[other.shape.len - dimensions ..];
    if (!std.mem.endsWith(usize, cell, v.shape)) return @import("../runtime.zig").shapeMismatch(name, &.{ v, other });
    const data = try a.alloc(f64, frameSize(cell));
    if (v.data.len == 0 and data.len != 0) return @import("../runtime.zig").shapeMismatch(name, &.{ v, other });
    for (data, 0..) |*item, i| item.* = v.data[i % v.data.len];
    return .{ .data = data, .shape = cell };
}

fn frameSize(frame: []const usize) usize {
    var size: usize = 1;
    for (frame) |dim| size *= dim;
    return size;
}

pub fn unkeepComponents(a: std.mem.Allocator, x: Value, dimensions: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    var outer: usize = 1;
    for (x.shape[0..axis]) |dim| outer = try std.math.mul(usize, outer, dim);
    var cell_size: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| cell_size = try std.math.mul(usize, cell_size, dim);
    const Same = struct {
        fn item(v: Value, rows: usize, w: usize, size: usize, i: usize, j: usize) bool {
            for (0..rows) |row| {
                const l = v.data[(row * w + i) * size ..][0..size];
                const r = v.data[(row * w + j) * size ..][0..size];
                // Uiua treats all NaNs as equal.
                for (l, r) |p, q| if (!(p == q or (std.math.isNan(p) and std.math.isNan(q)))) return false;
            }
            return true;
        }
    };
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(a);
    for (0..width) |i| {
        if (i == 0 or !Same.item(x, outer, width, cell_size, i - 1, i)) try starts.append(a, i);
    }
    const new_width = starts.items.len;
    const counts = try a.alloc(f64, new_width);
    for (starts.items, 0..) |start, k| {
        const end = if (k + 1 < new_width) starts.items[k + 1] else width;
        counts[k] = @floatFromInt(end - start);
    }
    const shape = try a.dupe(usize, x.shape);
    shape[axis] = new_width;
    const data = try a.alloc(f64, outer * new_width * cell_size);
    for (0..outer) |row| {
        for (starts.items, 0..) |start, k| {
            @memcpy(data[(row * new_width + k) * cell_size ..][0..cell_size], x.data[(row * width + start) * cell_size ..][0..cell_size]);
        }
    }
    const count_shape = try a.dupe(usize, &.{new_width});
    return .{ .tuple = try a.dupe(Value, &.{ .{ .data = data, .shape = shape }, .{ .data = counts, .shape = count_shape } }) };
}

fn keepSize(n: f64) !usize {
    if (!std.math.isFinite(n) or n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
    return @intFromFloat(n);
}

pub fn antibase10(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return antibase(a, x, .{ .data = &.{10} });
}

/// Uiua anti-base: collapse the trailing digit axis.
pub fn antibase(a: std.mem.Allocator, x: Value, bases: Value) !Value {
    if (x.tuple != null or bases.tuple != null or bases.shape.len > 1) return error.InvalidInput;
    const shape = x.shape[0 .. x.shape.len - @intFromBool(x.shape.len > 0)];
    const width = if (x.shape.len == 0) 1 else x.shape[x.shape.len - 1];
    var item_count: usize = 1;
    for (shape) |dim| item_count = try std.math.mul(usize, item_count, dim);
    const data = try a.alloc(f64, item_count);
    @memset(data, 0);
    for (data, 0..) |*output, i| {
        var j = width;
        while (j > 0) {
            j -= 1;
            var b: f64 = if (bases.shape.len == 0) bases.data[0] else if (j < bases.data.len) bases.data[j] else 1;
            if (bases.shape.len != 0 and std.math.isInf(b)) {
                b = 1;
                for (bases.data[0..@min(width - j, bases.data.len)]) |factor| {
                    if (!std.math.isInf(factor)) b *= factor;
                }
            }
            output.* = @mulAdd(f64, output.*, b, x.data[i * width + j]);
        }
    }
    return .{ .data = data, .shape = try a.dupe(usize, shape) };
}

/// Reorder the axes of `x`: axis `i` of the result is axis `permutation[i]` of `x`, so
/// `transpose,[1 0]` transposes a matrix. The permutation has one entry per axis of `x`.
pub fn transpose(a: std.mem.Allocator, x: Value, permutation: Value) !Value {
    if (x.tuple != null or permutation.tuple != null) return error.InvalidInput;
    const axes = try permutationAxes(a, permutation);
    const rank = x.shape.len;
    if (axes.len != rank) return error.InvalidInput;
    const strides = try a.alloc(usize, rank);
    var step: usize = 1;
    var axis = rank;
    while (axis > 0) {
        axis -= 1;
        strides[axis] = step;
        step *= x.shape[axis];
    }
    const shape = try a.alloc(usize, rank);
    const permuted_strides = try a.alloc(usize, rank);
    for (axes, shape, permuted_strides) |source, *size, *source_stride| {
        size.* = x.shape[source];
        source_stride.* = strides[source];
    }
    const data = try a.alloc(f64, x.data.len);
    const index = try a.alloc(usize, rank);
    @memset(index, 0);
    var source_offset: usize = 0;
    for (data) |*item| {
        item.* = x.data[source_offset];
        var i = rank;
        while (i > 0) {
            i -= 1;
            index[i] += 1;
            source_offset += permuted_strides[i];
            if (index[i] < shape[i]) break;
            source_offset -= index[i] * permuted_strides[i];
            index[i] = 0;
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Check that `permutation` is a vector holding each of `0..n` once, and return it as axis indices.
pub fn permutationAxes(a: std.mem.Allocator, permutation: Value) ![]usize {
    if (permutation.tuple != null or permutation.shape.len != 1) return error.InvalidInput;
    const n = permutation.data.len;
    const axes = try a.alloc(usize, n);
    const seen = try a.alloc(bool, n);
    defer a.free(seen);
    @memset(seen, false);
    for (permutation.data, axes) |number, *axis| {
        if (!std.math.isFinite(number) or number < 0 or @trunc(number) != number or number >= @as(f64, @floatFromInt(n))) return error.InvalidInput;
        axis.* = @intFromFloat(number);
        if (seen[axis.*]) return error.InvalidInput;
        seen[axis.*] = true;
    }
    return axes;
}

/// Parse Unicode code points as a number or a rectangular nested array literal.
pub fn literal_eval(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return @import("literal_eval.zig").evaluate(a, x, null);
}

/// Parse a literal, filling missing array cells with the scalar second argument.
pub fn @"literal_eval.pad"(a: std.mem.Allocator, x: Value, fill: Value) !Value {
    if (fill.tuple != null or fill.shape.len != 0 or fill.data.len != 1) return error.InvalidInput;
    return @import("literal_eval.zig").evaluate(a, x, fill.data[0]);
}
