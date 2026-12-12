//! Non-pervasive operations with a natural interpretation independent of axis selection.

const std = @import("std");
const Value = @import("../runtime.zig").Value;

/// Map each element through a two-column key/value table; a key missing from the table is an error.
pub fn case(a: std.mem.Allocator, x: Value, table: Value) !Value {
    return lookupTable(a, x, table, false);
}

/// Like case, but an element missing from the table is returned unchanged.
pub fn replace(a: std.mem.Allocator, x: Value, table: Value) !Value {
    return lookupTable(a, x, table, true);
}

fn lookupTable(a: std.mem.Allocator, x: Value, table: Value, identity: bool) !Value {
    if (x.tuple != null or table.tuple != null) return error.ExpectedArray;
    if (table.shape.len != 2 or table.shape[1] != 2) return @import("../runtime.zig").shapeMismatch("table must have two columns", &.{table});
    const data = try a.alloc(f64, x.data.len);
    for (x.data, data) |key, *output| {
        for (0..table.shape[0]) |row| {
            if (table.data[row * 2] == key) {
                output.* = table.data[row * 2 + 1];
                break;
            }
        } else {
            if (!identity) {
                std.debug.print("TableMiss: no match for {d}\n", .{key});
                return error.TableMiss;
            }
            output.* = key;
        }
    }
    return .{ .data = data, .shape = try a.dupe(usize, x.shape) };
}

/// Negate all but the first element of each trailing-axis vector.
pub fn conjugate(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len == 0 or x.data.len == 0) return x;
    const width = x.shape[x.shape.len - 1];
    const data = try a.alloc(f64, x.data.len);
    for (x.data, 0..) |number, i| {
        data[i] = if (i % width == 0) number else -number;
    }
    return .{ .data = data, .shape = x.shape };
}

/// N-fold Cartesian product of leading-axis cells, with the last choice varying fastest.
pub fn cartesian_pow(a: std.mem.Allocator, x: Value, exponent: Value) !Value {
    if (x.tuple != null or exponent.tuple != null) return error.ExpectedArray;
    if (x.shape.len == 0 or exponent.shape.len != 0 or exponent.data.len != 1)
        return error.InvalidInput;
    const number = exponent.data[0];
    if (!std.math.isFinite(number) or number < 0 or @trunc(number) != number or
        number >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
    const n: usize = @intFromFloat(number);
    const choices = x.shape[0];
    const combinations = try std.math.powi(usize, choices, n);
    var width: usize = 1;
    for (x.shape[1..]) |dimension| width = try std.math.mul(usize, width, dimension);
    const length_ = try std.math.mul(usize, try std.math.mul(usize, combinations, n), width);
    const shape = try a.alloc(usize, x.shape.len + 1);
    errdefer a.free(shape);
    shape[0] = combinations;
    shape[1] = n;
    @memcpy(shape[2..], x.shape[1..]);
    const data = try a.alloc(f64, length_);
    errdefer a.free(data);
    if (data.len != 0) {
        for (0..combinations) |combination| {
            var remaining = combination;
            var position = n;
            while (position > 0) {
                position -= 1;
                const choice = remaining % choices;
                remaining /= choices;
                const start = (combination * n + position) * width;
                @memcpy(data[start..][0..width], x.data[choice * width ..][0..width]);
            }
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Pick a cell by leading-axis coordinates, or a batch of coordinate vectors.
/// The last index axis holds coordinates; preceding axes shape the batch.
/// Tuple coordinates descend into elements; batches produce nested tuples.
pub fn pick(a: std.mem.Allocator, source: Value, indices: Value) !Value {
    if (indices.tuple != null) return error.ExpectedArray;
    if (source.tuple) |items| {
        if (indices.shape.len > 1) {
            const selected = try a.alloc(Value, indices.shape[0]);
            errdefer a.free(selected);
            var width: usize = 1;
            for (indices.shape[1..]) |dim| width = try std.math.mul(usize, width, dim);
            for (selected, 0..) |*item, i| {
                item.* = try pick(a, source, .{
                    .data = indices.data[i * width ..][0..width],
                    .shape = indices.shape[1..],
                });
            }
            return .{ .tuple = selected };
        }
        if (indices.data.len == 0) return source;
        const selected = items[try selectionIndex(indices.data[0], items.len)];
        if (indices.data.len == 1) return selected;
        return pick(a, selected, .{
            .data = indices.data[1..],
            .shape = &.{indices.data.len - 1},
        });
    }
    const depth = if (indices.shape.len == 0) @as(usize, 1) else indices.shape[indices.shape.len - 1];
    if (depth > source.shape.len) return error.InvalidInput;
    const batch = indices.shape[0..indices.shape.len -| 1];
    const trailing = source.shape[depth..];
    const shape = try a.alloc(usize, batch.len + trailing.len);
    errdefer a.free(shape);
    @memcpy(shape[0..batch.len], batch);
    @memcpy(shape[batch.len..], trailing);
    var cell_count: usize = 1;
    for (batch) |dim| cell_count = try std.math.mul(usize, cell_count, dim);
    var width: usize = 1;
    for (trailing) |dim| width = try std.math.mul(usize, width, dim);
    const data = try a.alloc(f64, try std.math.mul(usize, cell_count, width));
    errdefer a.free(data);
    // Uiua returns empty batches without resolving their coordinates.
    if (indices.shape.len > 1 and data.len == 0) return .{ .data = data, .shape = shape };
    for (0..cell_count) |cell| {
        var offset: usize = 0;
        for (source.shape[0..depth], indices.data[cell * depth ..][0..depth]) |dim, index| {
            offset = try std.math.add(usize, try std.math.mul(usize, offset, dim), try selectionIndex(index, dim));
        }
        const start = try std.math.mul(usize, offset, width);
        @memcpy(data[cell * width ..][0..width], source.data[start..][0..width]);
    }
    return .{ .data = data, .shape = shape };
}

/// Like `pick`, but a `:` index selects the whole axis: `slice,[: 1]` is the second column of a matrix.
/// A rank-2 index gives a `start end` range per axis: `slice,[1_3 0_2]`.
/// Returns the part of the array that `Focus` would apply its function to.
pub fn slice(a: std.mem.Allocator, source: Value, indices: Value) !Value {
    const selection = try @import("hofs.zig").Selection.init(a, source, indices);
    defer a.free(selection.offsets);
    errdefer a.free(selection.shape);
    return selection.get(a, source);
}

fn selectionIndex(index: f64, size: usize) !usize {
    if (!std.math.isFinite(index) or @trunc(index) != index) return error.InvalidInput;
    const limit: f64 = @floatFromInt(size);
    if (index >= limit or index < -limit or @abs(index) >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.IndexOutOfBounds;
    const magnitude: usize = @intFromFloat(@abs(index));
    return if (index < 0) size - magnitude else magnitude;
}

/// Uiua deshape: collect all elements into a single vector in storage order.
pub fn deshape(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return deshapeFrom(a, x, 0);
}

/// Combine the last two axes into one.
pub fn @"deshape.mat"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len < 2) return error.InvalidInput;
    return deshapeFrom(a, x, x.shape.len - 2);
}

/// Combine all axes but the first into one, leaving a matrix.
pub fn @"deshape.block"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return deshapeFrom(a, x, 1);
}

/// Combine all axes but the first two into one, leaving a rank-3 array.
pub fn @"deshape.cell"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return deshapeFrom(a, x, 2);
}

/// Keep the first `kept` axes and combine the rest into one trailing axis.
fn deshapeFrom(a: std.mem.Allocator, x: Value, kept: usize) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len < kept) return error.InvalidInput;
    var combined: usize = 1;
    for (x.shape[kept..]) |n| combined *= n;
    const shape = try a.alloc(usize, kept + 1);
    @memcpy(shape[0..kept], x.shape[0..kept]);
    shape[kept] = combined;
    return .{ .data = x.data, .shape = shape };
}

/// Remove leading and trailing Unicode whitespace from a vector of code points.
pub fn strip(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null or x.shape.len != 1) return error.InvalidInput;
    var start: usize = 0;
    var end = x.data.len;
    while (start < end and isWhitespace(x.data[start])) start += 1;
    while (end > start and isWhitespace(x.data[end - 1])) end -= 1;
    return .{ .data = x.data[start..end], .shape = try a.dupe(usize, &.{end - start}) };
}

/// Whether a code point has the Unicode White_Space property.
fn isWhitespace(number: f64) bool {
    if (!(number >= 0 and number <= 0x3000) or @trunc(number) != number) return false;
    const code_point: u32 = @intFromFloat(number);
    return switch (code_point) {
        0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
        else => false,
    };
}

/// Insert a length-1 axis into `x` at position `axis`, as numpy's expand_dims:
/// `axis` ranges over 0..rank, and a negative `axis` counts from the end, so -1 adds a trailing axis.
pub fn unsqueeze(a: std.mem.Allocator, x: Value, axis_: Value) !Value {
    if (x.tuple != null or axis_.tuple != null) return error.ExpectedArray;
    if (axis_.data.len != 1) return error.InvalidAxis;
    const axis = axis_.data[0];
    const rank: f64 = @floatFromInt(x.shape.len + 1);
    if (!std.math.isFinite(axis) or @trunc(axis) != axis or axis >= rank or axis < -rank) return error.InvalidAxis;
    const position: usize = if (axis < 0) @intFromFloat(rank + axis) else @intFromFloat(axis);
    const one = [_]usize{1};
    return .{ .data = x.data, .shape = try std.mem.concat(a, usize, &.{ x.shape[0..position], &one, x.shape[position..] }) };
}

/// Prepend length-1 axes to `x` until its rank is `rank`; a value already of that rank or more is unchanged.
pub fn fixrank(a: std.mem.Allocator, x: Value, rank_: Value) !Value {
    if (x.tuple != null or rank_.tuple != null) return error.ExpectedArray;
    if (rank_.data.len != 1) return error.InvalidInput;
    const rank = rank_.data[0];
    if (!std.math.isFinite(rank) or @trunc(rank) != rank or rank < 0) return error.InvalidInput;
    const target: usize = @intFromFloat(rank);
    if (target <= x.shape.len) return .{ .data = x.data, .shape = try a.dupe(usize, x.shape) };
    const shape = try a.alloc(usize, target);
    const extra = target - x.shape.len;
    @memset(shape[0..extra], 1);
    @memcpy(shape[extra..], x.shape);
    return .{ .data = x.data, .shape = shape };
}

/// Uiua's format string: fill each `_` hole of the format string `pattern` with an item of `x`, the
/// inverse of `antiformat`. A tuple gives its elements, an array its rows along the leading axis, but
/// with a single hole `x` fills it whole. A scalar is written as a number (`-2.5`, as `to_string`), a vector
/// as the string of its code points: `[1 3] |> format,"_ to _"` is `"1 to 3"`.
pub fn format(a: std.mem.Allocator, x: Value, pattern: Value) !Value {
    return formatHoles(a, x, pattern, .underscore);
}

/// `format` whose holes are `{}` rather than `_`: `[1 3] |> format.braces,"{} to {}"` is `"1 to 3"`.
/// A hole may name a type: `{s}` writes a scalar as the character of its code point rather than as a
/// number, so `[72 105] |> format.braces,"{s}{s}"` is `"Hi"`; a vector is a string either way.
pub fn @"format.braces"(a: std.mem.Allocator, x: Value, pattern: Value) !Value {
    return formatHoles(a, x, pattern, .braces);
}

const HoleSyntax = enum { underscore, braces };

/// A hole of a format string: where it starts, how long it is, and whether it writes a scalar as a character.
const Hole = struct { at: usize, len: usize, character: bool };

/// The first hole of `text` in `syntax`: `_`, or `{}` and `{s}`.
fn nextHole(text: []const f64, syntax: HoleSyntax) ?Hole {
    for (text, 0..) |c, i| switch (syntax) {
        .underscore => if (c == '_') return .{ .at = i, .len = 1, .character = false },
        .braces => {
            if (c != '{') continue;
            const after = text[i + 1 ..];
            if (after.len >= 1 and after[0] == '}') return .{ .at = i, .len = 2, .character = false };
            if (after.len >= 2 and after[0] == 's' and after[1] == '}') return .{ .at = i, .len = 3, .character = true };
        },
    };
    return null;
}

/// `format` with the holes of `pattern` written in `syntax`.
fn formatHoles(a: std.mem.Allocator, x: Value, pattern: Value, syntax: HoleSyntax) !Value {
    if (pattern.tuple != null) return error.ExpectedArray;
    if (pattern.shape.len > 1) return error.InvalidInput;
    var holes: usize = 0;
    var scan = pattern.data;
    while (nextHole(scan, syntax)) |hole| : (holes += 1) scan = scan[hole.at + hole.len ..];
    const items: []const Value = if (holes == 1) &.{x} else if (x.tuple) |elements| elements else try leadingRows(a, x);
    if (items.len != holes) {
        std.debug.print("FormatMismatch: the format string has {d} holes but got {d} values\n", .{ holes, items.len });
        return error.InvalidInput;
    }
    var text: std.ArrayList(f64) = .empty;
    defer text.deinit(a);
    var rest = pattern.data;
    for (items) |item| {
        const hole = nextHole(rest, syntax).?;
        try text.appendSlice(a, rest[0..hole.at]);
        rest = rest[hole.at + hole.len ..];
        if (item.tuple != null or item.shape.len > 1) return error.InvalidInput;
        if (item.shape.len == 1 or hole.character) {
            try text.appendSlice(a, item.data);
            continue;
        }
        const number = try std.fmt.allocPrint(a, "{d}", .{item.data[0]});
        defer a.free(number);
        for (number) |byte| try text.append(a, @floatFromInt(byte));
    }
    try text.appendSlice(a, rest);
    const shape = try a.dupe(usize, &.{text.items.len});
    return .{ .data = try text.toOwnedSlice(a), .shape = shape };
}

/// The rows of an array along its leading axis.
fn leadingRows(a: std.mem.Allocator, x: Value) ![]const Value {
    if (x.shape.len == 0) return a.dupe(Value, &.{x});
    const items = try a.alloc(Value, x.shape[0]);
    const width = if (x.shape[0] == 0) 0 else x.data.len / x.shape[0];
    for (items, 0..) |*item, i| item.* = .{ .data = x.data[i * width ..][0..width], .shape = x.shape[1..] };
    return items;
}

/// Uiua's un format string: match the string `x` against the format string `pattern`, in which each `_`
/// is a hole, and return what fills each hole. The whole string must match; a hole matches as few
/// characters as it can, but at least one unless only an empty match works. Each capture that parses
/// as a literal (`3`, `¯2.5`, `[1 2]`) becomes that number or array, any other stays a string.
/// A `*` is a hole whose text is matched but not captured, to skip a prefix or suffix:
/// `"1 at B" |> antiformat,"_ at *"` is `1`. A `*` that begins or ends the format string is optional
/// along with the text between it and the next hole, so `"1" |> antiformat,"_ at *"` is `1` too. A single capture is returned as is, like `format`
/// fills a single hole with its whole argument. Several captures of one shape are stacked, `"1 to 3" |> antiformat,"_ to _"` is `[1 3]`; otherwise they form a tuple.
pub fn antiformat(a: std.mem.Allocator, x: Value, pattern: Value) !Value {
    return antiformatQuiet(a, x, pattern) catch |err| {
        if (err == error.AntiformatMismatch) {
            std.debug.print("AntiformatMismatch: string did not match the format string\n", .{});
            printCodepoints(pattern.data);
            std.debug.print("\n-------------------------------------\n", .{});
            printCodepoints(x.data);
            std.debug.print("\n", .{});
        }
        return err;
    };
}

fn printCodepoints(data: []const f64) void {
    for (data) |c| {
        const code: u21 = if (c >= 0 and c <= 0x10FFFF) @intFromFloat(c) else '?';
        std.debug.print("{u}", .{code});
    }
}

/// `antiformat` that returns the empty array `[]` when the string does not match.
pub fn @"antiformat.empty"(a: std.mem.Allocator, x: Value, pattern: Value) !Value {
    return antiformatQuiet(a, x, pattern) catch |err| switch (err) {
        error.AntiformatMismatch => .{ .data = &.{}, .shape = try a.dupe(usize, &.{0}) },
        else => err,
    };
}

/// `antiformat` without printing a mismatch, for `Match` to try the next format string.
pub fn antiformatQuiet(a: std.mem.Allocator, x: Value, pattern: Value) !Value {
    if (x.tuple != null or pattern.tuple != null) return error.ExpectedArray;
    if (x.shape.len > 1 or pattern.shape.len > 1) return error.InvalidInput;
    var parts: std.ArrayList([]const f64) = .empty;
    defer parts.deinit(a);
    // Whether each hole is a `_` capture rather than a `*` wildcard.
    var kept: std.ArrayList(bool) = .empty;
    defer kept.deinit(a);
    var start: usize = 0;
    for (pattern.data, 0..) |c, i| if (c == '_' or c == '*') {
        try parts.append(a, pattern.data[start..i]);
        try kept.append(a, c == '_');
        start = i + 1;
    };
    try parts.append(a, pattern.data[start..]);
    const n = kept.items.len;
    // A `*` that begins or ends the pattern is optional together with the text between it and the
    // neighbouring hole, so `_\n*` also matches a string that ends right after the `_`. The plain match
    // is tried first, then without the trailing `*`, then without the leading one, then without both.
    const can_drop_last = n >= 2 and !kept.items[n - 1] and parts.items[n].len == 0;
    const can_drop_first = n >= 2 and !kept.items[0] and parts.items[0].len == 0;
    const all_bounds = try a.alloc([2]usize, n);
    defer a.free(all_bounds);
    var matched = false;
    var drop: u2 = 0;
    while (!matched) : (drop += 1) {
        const drop_last = drop & 1 != 0;
        const drop_first = drop & 2 != 0;
        if ((drop_last and !can_drop_last) or (drop_first and !can_drop_first)) {
            if (drop == 3) break;
            continue;
        }
        if (drop_first and drop_last and n < 3) break;
        const first: usize = if (drop_first) 1 else 0;
        const last: usize = if (drop_last) n - 1 else n;
        const trimmed = try a.dupe([]const f64, parts.items[first .. last + 1]);
        defer a.free(trimmed);
        if (drop_first) trimmed[0] = &.{};
        if (drop_last) trimmed[trimmed.len - 1] = &.{};
        matched = std.mem.startsWith(f64, x.data, trimmed[0]) and
            matchHoles(x.data, trimmed[1..], trimmed[0].len, all_bounds[first..last]);
        if (drop == 3) break;
    }
    if (!matched) return error.AntiformatMismatch;
    const holes = std.mem.count(bool, kept.items, &.{true});
    const bounds = try a.alloc([2]usize, holes);
    defer a.free(bounds);
    var hole: usize = 0;
    for (all_bounds, kept.items) |bound, keep| if (keep) {
        bounds[hole] = bound;
        hole += 1;
    };
    const captures = try a.alloc(Value, holes);
    for (captures, bounds) |*capture, bound| {
        const text: Value = .{ .data = x.data[bound[0]..bound[1]], .shape = try a.dupe(usize, &.{bound[1] - bound[0]}) };
        capture.* = @import("literal_eval.zig").evaluate(a, text, null) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => text,
        };
    }
    if (holes == 0) return .{ .tuple = captures };
    if (holes == 1) return captures[0];
    for (captures[1..]) |capture| {
        if (!std.mem.eql(usize, capture.shape, captures[0].shape)) return .{ .tuple = captures };
    }
    const width = captures[0].data.len;
    const data = try a.alloc(f64, holes * width);
    for (captures, 0..) |capture, i| @memcpy(data[i * width ..][0..width], capture.data);
    return .{ .data = data, .shape = try std.mem.concat(a, usize, &.{ &.{holes}, captures[0].shape }) };
}

/// Find where each hole ends, the hole starting at `start` and followed by `rest[0]`, by backtracking
/// as the regex `(.+?|.*)` would; the last part must end the string.
fn matchHoles(text: []const f64, rest: []const []const f64, start: usize, bounds: [][2]usize) bool {
    if (rest.len == 0) return start == text.len;
    const literal = rest[0];
    if (text.len - start < literal.len) return false;
    const room = text.len - start - literal.len;
    // Non-empty lengths first, shortest first, then the empty capture.
    for (0..room + 1) |k| {
        const len = if (k == room) 0 else k + 1;
        const end = start + len;
        if (!std.mem.eql(f64, text[end..][0..literal.len], literal)) continue;
        if (matchHoles(text, rest[1..], end + literal.len, bounds[1..])) {
            bounds[0] = .{ start, end };
            return true;
        }
    }
    return false;
}

/// Remove every length-one axis without changing the array's data.
pub fn squeeze(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    var rank: usize = 0;
    for (x.shape) |dimension| {
        if (dimension != 1) rank += 1;
    }
    if (rank == x.shape.len) return x;
    const shape = try a.alloc(usize, rank);
    var axis: usize = 0;
    for (x.shape) |dimension| {
        if (dimension != 1) {
            shape[axis] = dimension;
            axis += 1;
        }
    }
    return .{ .data = x.data, .shape = shape };
}

/// Print a value and return it unchanged.
pub fn debug(a: std.mem.Allocator, x: Value, _: Value) !Value {
    try @import("../logging.zig").printArguments(a, x, null, .numbers, null);
    return x;
}

/// Print a value's shape and return it unchanged.
pub fn debugshape(_: std.mem.Allocator, x: Value, _: Value) !Value {
    try @import("../logging.zig").printShapes(x, null, null);
    return x;
}

/// Print a value's shape and return it unchanged.
pub const @"debug.shape" = debugshape;

/// Print rows as Unicode strings and return the original numeric value.
pub fn @"debug.str"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    try @import("../logging.zig").printArguments(a, x, null, .strings, null);
    return x;
}

/// Print the trailing `re im` pairs as complex numbers and return the original value.
pub fn @"debug.complex"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    try @import("../logging.zig").printArguments(a, x, null, .complex, null);
    return x;
}

/// Print each trailing vector as a strand `1_2_3` and return the original value.
pub fn @"debug.vec"(a: std.mem.Allocator, x: Value, _: Value) !Value {
    try @import("../logging.zig").printArguments(a, x, null, .vec, null);
    return x;
}

/// Print the second argument as a Unicode string and return the first unchanged.
pub fn print(a: std.mem.Allocator, x: Value, message: Value) !Value {
    try @import("../logging.zig").printArguments(a, message, null, .strings, null);
    return x;
}

/// Integers from start up to, but excluding, sentinel. Reversed bounds are empty.
pub fn range(a: std.mem.Allocator, start: Value, sentinel: Value) !Value {
    return integerRange(a, start, sentinel, false);
}

/// Integers from start through end, including both bounds. Reversed bounds are empty.
pub fn range_inclusive(a: std.mem.Allocator, start: Value, end: Value) !Value {
    return integerRange(a, start, end, true);
}

/// Elementwise membership in the inclusive interval [lower, upper].
pub fn @"in.closed"(a: std.mem.Allocator, x: Value, bounds: Value) !Value {
    if (x.tuple != null or bounds.tuple != null or
        bounds.shape.len != 1 or bounds.shape[0] != 2 or bounds.data.len != 2)
        return error.InvalidInput;
    const data = try a.alloc(f64, x.data.len);
    for (x.data, data) |item, *result| {
        result.* = @floatFromInt(@intFromBool(item >= bounds.data[0] and item <= bounds.data[1]));
    }
    return .{ .data = data, .shape = x.shape };
}

fn integerRange(a: std.mem.Allocator, start: Value, sentinel: Value, inclusive: bool) !Value {
    if (start.tuple != null or sentinel.tuple != null or
        start.shape.len != 0 or sentinel.shape.len != 0 or
        start.data.len != 1 or sentinel.data.len != 1) return error.InvalidInput;
    const begin = start.data[0];
    const end = sentinel.data[0];
    if (!std.math.isFinite(begin) or !std.math.isFinite(end) or
        @trunc(begin) != begin or @trunc(end) != end) return error.InvalidInput;
    const range_length = if (end < begin) 0 else end - begin + @as(f64, if (inclusive) 1 else 0);
    if (range_length >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
    const size: usize = @intFromFloat(range_length);
    const data = try a.alloc(f64, size);
    for (data, 0..) |*item, i| item.* = begin + @as(f64, @floatFromInt(i));
    return .{ .data = data, .shape = try a.dupe(usize, &.{size}) };
}

/// Uiua range: a scalar n gives 0..n (negative n gives -1, -2, ..., n);
/// a shape vector gives every coordinate of that shape, with a trailing axis
/// of length rank. Negative dimensions count down from -1 along that axis.
pub fn iota(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null or x.shape.len > 1 or (x.shape.len == 0 and x.data.len != 1) or
        x.data.len >= 100) return error.InvalidInput;
    const dims = try a.alloc(usize, x.data.len);
    defer a.free(dims);
    for (x.data, dims) |n, *dim| {
        if (!std.math.isFinite(n) or @trunc(n) != n or
            @abs(n) >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
        dim.* = @intFromFloat(@abs(n));
    }
    const scalar = x.shape.len == 0;
    const rank = dims.len;
    const shape = try a.alloc(usize, if (scalar) 1 else rank + 1);
    errdefer a.free(shape);
    var count: usize = 1;
    for (dims) |dim| count = try std.math.mul(usize, count, dim);
    if (scalar) shape[0] = dims[0] else {
        @memcpy(shape[0..rank], dims);
        shape[rank] = rank;
    }
    const width = if (scalar) 1 else rank;
    const data = try a.alloc(f64, try std.math.mul(usize, count, width));
    for (0..count) |cell| {
        var remaining = cell;
        var axis = rank;
        while (axis > 0) {
            axis -= 1;
            const index: f64 = @floatFromInt(remaining % dims[axis]);
            remaining /= dims[axis];
            data[cell * width + axis] = if (x.data[axis] < 0) -1 - index else index;
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Extract integer-bearing lines as rows of a matrix, or a tuple of rows when their lengths differ.
/// A '-' directly before a run of digits makes it negative.
pub fn ints2d(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return extractNumbers(a, x, true, true, true);
}

/// As ints2d, but every number is non-negative: a '-' is a separator.
pub fn nats2d(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return extractNumbers(a, x, true, true, false);
}

/// Extract individual ASCII digits as a vector.
pub fn digits(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return extractNumbers(a, x, false, false, false);
}

/// Extract digit-bearing lines as equally sized rows of a matrix.
pub fn digits2d(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return extractNumbers(a, x, true, false, false);
}

pub fn extractNumbers(a: std.mem.Allocator, x: Value, matrix: bool, integers: bool, signed: bool) !Value {
    if (x.tuple != null or x.shape.len > 1) return error.InvalidInput;
    var numbers: std.ArrayList(f64) = .empty;
    defer numbers.deinit(a);
    var row_ends: std.ArrayList(usize) = .empty;
    defer row_ends.deinit(a);
    var width: ?usize = null;
    var ragged = false;
    var row_start: usize = 0;
    var rows: usize = 0;
    var number: f64 = 0;
    var in_digits = false;
    var negative = false;
    for (0..x.data.len + 1) |i| {
        const character = if (i < x.data.len) x.data[i] else '\n';
        if (!std.math.isFinite(character) or character < 0 or character > 0x10ffff or
            @trunc(character) != character or (character >= 0xd800 and character <= 0xdfff))
            return error.InvalidInput;
        if (character >= '0' and character <= '9') {
            if (integers) {
                if (!in_digits) negative = signed and i > 0 and x.data[i - 1] == '-';
                number = number * 10 + character - '0';
                in_digits = true;
            } else {
                try numbers.append(a, character - '0');
            }
        } else if (in_digits) {
            try numbers.append(a, if (negative) -number else number);
            number = 0;
            in_digits = false;
        }
        if (matrix and character == '\n' and numbers.items.len > row_start) {
            const row_width = numbers.items.len - row_start;
            if (width) |expected| {
                if (row_width != expected) ragged = true;
            } else width = row_width;
            rows += 1;
            row_start = numbers.items.len;
            try row_ends.append(a, row_start);
        }
    }
    // Rows of differing lengths become a tuple of row vectors, as split does.
    if (ragged) {
        const data = try numbers.toOwnedSlice(a);
        errdefer a.free(data);
        const pieces = try a.alloc(Value, rows);
        var built: usize = 0;
        errdefer {
            for (pieces[0..built]) |piece| a.free(piece.shape);
            a.free(pieces);
        }
        var start: usize = 0;
        for (row_ends.items, pieces) |end, *piece| {
            piece.* = .{ .data = data[start..end], .shape = try a.dupe(usize, &.{end - start}) };
            built += 1;
            start = end;
        }
        return .{ .tuple = pieces };
    }
    const shape = if (matrix)
        try a.dupe(usize, &.{ rows, width orelse 0 })
    else
        try a.dupe(usize, &.{numbers.items.len});
    errdefer a.free(shape);
    return .{ .data = try numbers.toOwnedSlice(a), .shape = shape };
}

/// Format each scalar as characters, appending a character axis to the shape.
pub fn to_string(a: std.mem.Allocator, x: Value, _: Value) !Value {
    if (x.tuple != null) return error.ExpectedArray;
    var text: std.Io.Writer.Allocating = .init(a);
    defer text.deinit();
    var width: usize = 0;
    for (x.data, 0..) |number, i| {
        const start = text.written().len;
        try text.writer.print("{d}", .{number});
        const length_ = text.written().len - start;
        if (i == 0) width = length_ else if (length_ != width) {
            std.debug.print("Formatted widths differ: {d} and {d}\n", .{ width, length_ });
            return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ .{ .data = x.data[0..1] }, .{ .data = x.data[i..][0..1] } });
        }
    }
    const bytes = text.written();
    const data = try a.alloc(f64, bytes.len);
    for (bytes, data) |byte, *character| character.* = @floatFromInt(byte);
    const shape = try a.alloc(usize, x.shape.len + 1);
    @memcpy(shape[0..x.shape.len], x.shape);
    shape[x.shape.len] = width;
    return .{ .data = data, .shape = shape };
}

/// Construct a pair without requiring equally shaped values.
pub fn tuple(a: std.mem.Allocator, x: Value, y: Value) !Value {
    return .{ .tuple = try a.dupe(Value, &.{ x, y }) };
}

fn natural(value: f64) !usize {
    if (!std.math.isFinite(value) or value < 0 or @trunc(value) != value or
        value >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
    return @intFromFloat(value);
}

/// Ones on the main diagonal of a shape; a scalar requests a square matrix.
pub fn eye(a: std.mem.Allocator, dimensions: Value, _: Value) !Value {
    if (dimensions.tuple != null or dimensions.shape.len > 1) return error.InvalidInput;
    const scalar = dimensions.shape.len == 0;
    if (scalar and dimensions.data.len != 1) return error.InvalidInput;
    const shape = try a.alloc(usize, if (scalar) 2 else dimensions.data.len);
    errdefer a.free(shape);
    for (shape, 0..) |*dimension, axis| {
        dimension.* = try natural(dimensions.data[if (scalar) 0 else axis]);
    }
    var count: usize = 1;
    var diagonal: usize = if (shape.len == 0) 1 else std.math.maxInt(usize);
    for (shape) |dimension| {
        count = try std.math.mul(usize, count, dimension);
        diagonal = @min(diagonal, dimension);
    }
    const data = try a.alloc(f64, count);
    @memset(data, 0);
    for (0..diagonal) |i| {
        var index: usize = 0;
        for (shape) |dimension| index = index * dimension + i;
        data[index] = 1;
    }
    return .{ .data = data, .shape = shape };
}

/// Repeat each index (or coordinate row) by its natural-number count, as in Uiua.
pub fn where(a: std.mem.Allocator, value: Value, _: Value) !Value {
    if (value.tuple != null) return error.InvalidInput;
    var total: usize = 0;
    for (value.data) |count| total = try std.math.add(usize, total, try natural(count));
    const rank = value.shape.len;
    const width = @max(1, rank);
    const data = try a.alloc(f64, try std.math.mul(usize, total, width));
    errdefer a.free(data);
    var offset: usize = 0;
    for (value.data, 0..) |count, index| {
        const repetitions = try natural(count);
        if (repetitions == 0) continue;
        const row = data[offset..][0..width];
        if (rank <= 1) {
            row[0] = @floatFromInt(index);
        } else {
            var remaining = index;
            var axis = rank;
            while (axis > 0) {
                axis -= 1;
                row[axis] = @floatFromInt(remaining % value.shape[axis]);
                remaining /= value.shape[axis];
            }
        }
        // Decode each coordinate once, then copy it for repeated occurrences.
        for (1..repetitions) |repetition| @memcpy(data[offset + repetition * width ..][0..width], row);
        offset += repetitions * width;
    }
    const shape = try a.alloc(usize, if (rank <= 1) 1 else 2);
    shape[0] = total;
    if (rank > 1) shape[1] = rank;
    return .{ .data = data, .shape = shape };
}

/// Count indices or coordinate rows, inferring each axis from its maximum index.
pub fn unwhere(a: std.mem.Allocator, value: Value, _: Value) !Value {
    if (value.tuple != null or value.shape.len > 2) return error.InvalidInput;
    const coordinates = value.shape.len == 2;
    const rank = if (coordinates) value.shape[1] else 1;
    const rows = if (coordinates) value.shape[0] else value.data.len;
    const shape = try a.alloc(usize, rank);
    errdefer a.free(shape);
    @memset(shape, 0);
    for (value.data, 0..) |item, i| {
        const size = try std.math.add(usize, try natural(item), 1);
        const axis = if (coordinates) i % rank else 0;
        shape[axis] = @max(shape[axis], size);
    }
    var size: usize = 1;
    for (shape) |dim| size = try std.math.mul(usize, size, dim);
    const data = try a.alloc(f64, size);
    @memset(data, 0);
    for (0..rows) |row| {
        var index: usize = 0;
        for (shape, 0..) |dim, axis| {
            // All indices were validated while inferring the shape above.
            const coordinate: usize = @intFromFloat(value.data[if (coordinates) row * rank + axis else row]);
            index = index * dim + coordinate;
        }
        data[index] += 1;
    }
    return .{ .data = data, .shape = shape };
}

/// Count directed edge pairs, padding the smaller axis with zeros to make a square.
pub fn adjacency_matrix(a: std.mem.Allocator, value: Value, unused: Value) !Value {
    if (value.tuple != null or value.shape.len != 2 or value.shape[1] != 2) return error.InvalidInput;
    const matrix = try unwhere(a, value, unused);
    const side = @max(matrix.shape[0], matrix.shape[1]);
    if (matrix.shape[0] == matrix.shape[1]) return matrix;
    defer a.free(matrix.data);
    defer a.free(matrix.shape);
    const shape = try a.dupe(usize, &.{ side, side });
    errdefer a.free(shape);
    const data = try a.alloc(f64, try std.math.mul(usize, side, side));
    @memset(data, 0);
    for (0..matrix.shape[0]) |row| {
        @memcpy(data[row * side ..][0..matrix.shape[1]], matrix.data[row * matrix.shape[1] ..][0..matrix.shape[1]]);
    }
    return .{ .data = data, .shape = shape };
}

/// Dimension sizes as a vector, as in Uiua; scalars have an empty shape.
/// A tuple is a rank 1 array of heterogeneous elements, so its shape is its length.
pub fn arrayShape(a: std.mem.Allocator, value: Value, _: Value) !Value {
    if (value.tuple) |items| {
        const data = try a.dupe(f64, &.{@floatFromInt(items.len)});
        errdefer a.free(data);
        return .{ .data = data, .shape = try a.dupe(usize, &.{1}) };
    }
    const data = try a.alloc(f64, value.shape.len);
    errdefer a.free(data);
    for (value.shape, data) |dimension, *item| item.* = @floatFromInt(dimension);
    return .{ .data = data, .shape = try a.dupe(usize, &.{value.shape.len}) };
}

/// The length of axis `y` of `x`, elementwise over `y`; a negative `y` counts from the end,
/// and an axis that does not exist has length 1.
pub fn tally(a: std.mem.Allocator, value: Value, axes: Value) !Value {
    if (value.tuple != null or axes.tuple != null) return error.ExpectedArray;
    const data = try a.alloc(f64, axes.data.len);
    errdefer a.free(data);
    const rank: f64 = @floatFromInt(value.shape.len);
    for (axes.data, data) |axis, *item| {
        if (std.math.isNan(axis) or @trunc(axis) != axis) return error.InvalidInput;
        const i = if (axis < 0) axis + rank else axis;
        item.* = if (i < 0 or i >= rank) 1 else @floatFromInt(value.shape[@intFromFloat(i)]);
    }
    return .{ .data = data, .shape = try a.dupe(usize, axes.shape) };
}

/// Uiua reshape without fill: scalar repetition, cyclic lists, and inferred axes.
pub fn reshape(a: std.mem.Allocator, value: Value, dimensions: Value) !Value {
    return reshapeWith(a, value, dimensions, null);
}

/// Uiua reshape under fill: missing elements take the fill instead of cycling, a scalar
/// count keeps one copy followed by rows of fill, and an inferred axis rounds up.
pub fn reshapeFill(a: std.mem.Allocator, value: Value, dimensions: Value, fill_value: f64) !Value {
    return reshapeWith(a, value, dimensions, fill_value);
}

fn reshapeWith(a: std.mem.Allocator, value: Value, dimensions: Value, fill_value: ?f64) !Value {
    if (value.tuple != null or dimensions.tuple != null or dimensions.shape.len > 1 or dimensions.data.len >= 100) return error.InvalidInput;
    const scalar = dimensions.shape.len == 0;
    if (scalar and dimensions.data.len != 1) return error.InvalidInput;
    const shape = try a.alloc(usize, if (scalar) value.shape.len + 1 else dimensions.data.len);
    var inferred: ?usize = null;
    var count: usize = 1;
    for (dimensions.data, 0..) |n, i| {
        if (std.math.isInf(n)) {
            if (scalar) {
                if (n > 0) return value;
                return reverseReshapeRows(a, value);
            }
            if (inferred != null) return error.InvalidInput;
            inferred = i;
            shape[i] = 1;
        } else {
            if (std.math.isNan(n) or @trunc(n) != n or @abs(n) >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
            shape[i] = @intFromFloat(@abs(n));
            count = try std.math.mul(usize, count, shape[i]);
        }
    }
    if (scalar) {
        @memcpy(shape[1..], value.shape);
        count = try std.math.mul(usize, count, value.data.len);
    } else if (inferred) |i| {
        if (count == 0) return error.InvalidInput;
        shape[i] = if (fill_value != null) std.math.divCeil(usize, value.data.len, count) catch unreachable else value.data.len / count;
        count = try std.math.mul(usize, count, shape[i]);
    }
    if (count > 0 and value.data.len == 0 and fill_value == null) return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ value, dimensions });
    const source = if (scalar and dimensions.data[0] < 0) try reverseReshapeRows(a, value) else value;
    const data = try a.alloc(f64, count);
    for (data, 0..) |*item, i| {
        var index = i;
        if (!scalar) {
            var stride: usize = 1;
            var axis = shape.len;
            while (axis > 0) {
                axis -= 1;
                const dim = shape[axis];
                const coordinate = i / stride % dim;
                if (dimensions.data[axis] < 0) {
                    index -= coordinate * stride;
                    index += (dim - 1 - coordinate) * stride;
                }
                stride *= dim;
            }
        }
        // Under fill the data appears once (a scalar count keeps one copy) and the rest is fill.
        item.* = if (fill_value) |f| (if (index < source.data.len) source.data[index] else f) else source.data[index % source.data.len];
    }
    return .{ .data = data, .shape = shape };
}

fn reverseReshapeRows(a: std.mem.Allocator, value: Value) !Value {
    if (value.shape.len == 0 or value.data.len == 0) return value;
    const rows = value.shape[0];
    const width = value.data.len / rows;
    const data = try a.alloc(f64, value.data.len);
    for (0..rows) |i| @memcpy(data[i * width ..][0..width], value.data[(rows - 1 - i) * width ..][0..width]);
    return .{ .data = data, .shape = value.shape };
}

/// Repeat data cyclically to fill the requested shape.
pub fn fill(a: std.mem.Allocator, x: Value, y: Value) !Value {
    if (x.shape.len == 0 and y.shape.len != 0) return full(a, x, y);
    return full(a, y, x);
}

/// Like fill, with the shape bound as the second argument.
pub fn full(a: std.mem.Allocator, value: Value, dimensions: Value) !Value {
    if (value.tuple != null or dimensions.tuple != null or dimensions.shape.len > 1) return error.InvalidInput;
    const shape = try a.alloc(usize, dimensions.data.len);
    var count: usize = 1;
    for (dimensions.data, shape) |n, *dimension| {
        if (!std.math.isFinite(n) or n < 0 or @trunc(n) != n or n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
        dimension.* = @intFromFloat(n);
        count = try std.math.mul(usize, count, dimension.*);
    }
    if (count != 0 and value.data.len == 0) return @import("../runtime.zig").shapeMismatch(@src().fn_name, &.{ value, dimensions });
    const data = try a.alloc(f64, count);
    for (data, 0..) |*item, i| item.* = value.data[i % value.data.len];
    return .{ .data = data, .shape = shape };
}

pub fn base10(a: std.mem.Allocator, x: Value, _: Value) !Value {
    return base(a, x, .{ .data = &.{10} });
}

fn validateBase(b: f64) !void {
    if (b == 0 or b == 1 or b == -1 or std.math.isNan(b) or (b > -1 and b < 0))
        return error.InvalidInput;
}

fn digitCount(n: f64, b: f64) !usize {
    if (n == 0) return 0;
    const logarithm = if (b == 2) @log2(@abs(n)) else if (b == 10) @log10(@abs(n)) else @log(@abs(n)) / @log(b);
    if (std.math.isNan(logarithm) or logarithm < 0) return 1;
    if (!std.math.isFinite(logarithm) or logarithm >= @as(f64, @floatFromInt(std.math.maxInt(usize) - 1))) return error.InvalidInput;
    return @as(usize, @intFromFloat(logarithm)) + 1;
}

pub fn base(a: std.mem.Allocator, x: Value, bases: Value) !Value {
    if (x.tuple != null or bases.tuple != null or bases.shape.len > 1) return error.InvalidInput;
    const scalar = bases.shape.len == 0;
    for (bases.data) |b| {
        try validateBase(b);
        if (std.math.isNegativeInf(b) or (scalar and !std.math.isFinite(b))) return error.InvalidInput;
    }
    for (x.data) |n| if (std.math.isInf(n)) return error.InvalidInput;
    var width: usize = if (scalar) 0 else bases.data.len;
    var negative_digits: std.ArrayList(f64) = .empty;
    defer negative_digits.deinit(a);
    const b = if (scalar) bases.data[0] else 0;
    if (scalar) {
        for (x.data) |n| {
            if (b > 0) {
                width = @max(width, try digitCount(n, b));
            } else {
                var remaining = n;
                var count: usize = 0;
                while (@abs(remaining) > std.math.floatEps(f64)) {
                    const digit = @mod(remaining, -b);
                    try negative_digits.append(a, digit);
                    remaining = @round((remaining - digit) / b);
                    count += 1;
                }
                width = @max(width, count);
                // NaN marks the end of each variable-length row.
                try negative_digits.append(a, std.math.nan(f64));
            }
        }
    }
    const shape = try a.alloc(usize, x.shape.len + 1);
    @memcpy(shape[0..x.shape.len], x.shape);
    shape[x.shape.len] = width;
    const data = try a.alloc(f64, try std.math.mul(usize, x.data.len, width));
    @memset(data, 0);
    var offset: usize = 0;
    for (x.data, 0..) |n, i| {
        if (scalar and b < 0) {
            var j: usize = 0;
            while (!std.math.isNan(negative_digits.items[offset])) : (offset += 1) {
                data[i * width + j] = negative_digits.items[offset];
                j += 1;
            }
            offset += 1;
        } else {
            var remaining = if (scalar) @abs(n) else n;
            for (0..width) |j| {
                const divisor = if (scalar) b else bases.data[j];
                if (scalar) {
                    const quotient = @floor(remaining / divisor);
                    data[i * width + j] = @mulAdd(f64, quotient, -divisor, remaining) * (if (n < 0) @as(f64, -1) else 1);
                    remaining = quotient;
                } else {
                    if (std.math.isPositiveInf(remaining)) {
                        data[i * width + j] = remaining;
                        break;
                    }
                    const digit = @mod(remaining, @abs(divisor));
                    data[i * width + j] = digit;
                    const remainder = @rem(remaining, divisor);
                    remaining = @trunc(remaining / divisor);
                    if (remainder < 0) remaining += if (divisor < 0) @as(f64, 1) else -1;
                }
            }
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Pair `x` and `y` componentwise along a new trailing axis of length 2, broadcasting like numpy:
/// `[1 2 3] [4 5 6]` gives `[1_4 2_5 3_6]` and `1 [2 3 4]` gives `[1_2 1_3 1_4]`.
pub fn couple(a: std.mem.Allocator, x: Value, y: Value) !Value {
    const Pair = struct {
        fn f(l: f64, r: f64, out: *[2]f64) void {
            out.* = .{ l, r };
        }
    };
    return @import("pervasives.zig").broadcastZip(a, x, y, "couple", 2, Pair.f);
}

pub fn id(_: std.mem.Allocator, x: Value, _: Value) !Value {
    return x;
}

/// Kite (KI): return the second argument.
pub fn kite(_: std.mem.Allocator, _: Value, y: Value) !Value {
    return y;
}

/// Kestrel (K): return the first argument.
pub fn kestrel(_: std.mem.Allocator, x: Value, _: Value) !Value {
    return x;
}
