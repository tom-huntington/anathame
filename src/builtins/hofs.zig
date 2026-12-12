//! Higher-order builtin implementations. Evaluation dispatch remains in runtime.zig.

const std = @import("std");
const Value = @import("../runtime.zig").Value;

const runtime = @import("../runtime.zig");
const ReservedBumpAllocator = @import("../reserved_bump_allocator.zig").ReservedBumpAllocator;
const evaluateScope = runtime.evaluateScope;
const functionArity = runtime.functionArity;
const shapeMismatch = runtime.shapeMismatch;
const firstResult = runtime.firstResult;

/// Each branch receives the same inputs; choice axes precede the result axes.
pub fn superposition(memory: *ReservedBumpAllocator, p: @FieldType(@import("../parser.zig").Instruction, "superposition"), x: Value, y: Value) anyerror!Value {
    const a = memory.allocator();
    var data: std.ArrayList(f64) = .empty;
    var result_shape: ?[]const usize = null;
    for (p.branches) |branch| {
        const result = try evaluateScope(memory, branch, x, y);
        if (result.tuple != null) return error.ExpectedArray;
        if (result_shape) |shape| {
            if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
        } else result_shape = result.shape;
        try data.appendSlice(a, result.data);
    }
    const shape = try std.mem.concat(a, usize, &.{ p.shape, result_shape.? });
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Apply each function to x; stack rectangular results, otherwise return a tuple.
pub fn fanout(memory: *ReservedBumpAllocator, x: Value, functions: []const @import("../parser.zig").Instruction) anyerror!Value {
    const a = memory.allocator();
    const results = try a.alloc(Value, functions.len);
    var rectangular = true;
    var data: std.ArrayList(f64) = .empty;
    for (functions, results, 0..) |function, *result, i| {
        result.* = try evaluateScope(memory, &.{function}, x, x);
        if (result.tuple != null or (i > 0 and !std.mem.eql(usize, results[0].shape, result.shape))) rectangular = false;
        if (rectangular) try data.appendSlice(a, result.data);
    }
    if (!rectangular) return .{ .tuple = results };
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{functions.len}, results[0].shape }) };
}

/// Antiformat `x` with the first format string that matches it, then apply that format string's function to the captures.
pub fn match(memory: *ReservedBumpAllocator, x: Value, arms: @FieldType(@import("../parser.zig").Instruction, "match")) anyerror!Value {
    const a = memory.allocator();
    for (arms.patterns, arms.functions) |pattern, function| {
        const captures = @import("axis_monomorphic.zig").antiformatQuiet(a, x, pattern) catch |err| switch (err) {
            error.AntiformatMismatch => continue,
            else => return err,
        };
        return evaluateScope(memory, &.{function}, captures, captures);
    }
    var text: std.Io.Writer.Allocating = .init(a);
    @import("../display.zig").writeString(a, &text.writer, x) catch {};
    std.debug.print("MatchFailed: no format string matched {s}\n", .{text.written()});
    return error.MatchFailed;
}

/// Split and map each piece; stack rectangular results, otherwise return a tuple.
pub fn splitMap(memory: *ReservedBumpAllocator, x: Value, delimiter: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    if (functionArity(function.*) != 1) return error.WrongNumberOfArguments;
    const a = memory.allocator();
    const pieces = try @import("axis_polymorphic.zig").split(a, x, delimiter);
    const count = if (pieces.tuple) |items| items.len else pieces.shape[0];
    const probes = if (pieces.tuple != null) count else @max(count, 1);
    const results = try a.alloc(Value, probes);
    var rectangular = true;
    var data: std.ArrayList(f64) = .empty;
    for (results, 0..) |*result, i| {
        const item = if (pieces.tuple) |items| items[i] else try rowArgument(a, pieces, i);
        result.* = try evaluateScope(memory, &.{function.*}, item, item);
        if (result.tuple != null or (i > 0 and !std.mem.eql(usize, results[0].shape, result.shape))) rectangular = false;
        if (rectangular and i < count) try data.appendSlice(a, result.data);
    }
    if (!rectangular) return .{ .tuple = results[0..count] };
    const shape: []const usize = if (results.len == 0) &.{} else results[0].shape;
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, shape }) };
}

/// Stack positive marker runs; unequal runs return (rows, cumulative row offsets).
pub fn partition(memory: *ReservedBumpAllocator, x: Value, markers: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    const a = memory.allocator();
    if (x.tuple != null or markers.tuple != null) return error.InvalidInput;
    if (markers.shape.len != 1) return error.InvalidInput;
    if (x.shape.len == 0 or x.shape[0] != markers.data.len) return shapeMismatch(@src().fn_name, &.{ x, markers });
    for (markers.data) |marker| {
        if (!std.math.isFinite(marker) or @trunc(marker) != marker or marker < -9223372036854775808.0 or marker >= 9223372036854775808.0) return error.InvalidInput;
    }
    var data: std.ArrayList(f64) = .empty;
    var offsets: std.ArrayList(f64) = .empty;
    try offsets.append(a, 0);
    var jagged = false;
    var groups: usize = 0;
    var group_len: usize = 0;
    const row_len = if (x.shape[0] == 0) 0 else x.data.len / x.shape[0];
    var output_shape: ?[]const usize = null;
    var scalar_output = false;
    var i: usize = 0;
    while (i < markers.data.len) {
        const start = i;
        const marker = markers.data[i];
        i += 1;
        while (i < markers.data.len and markers.data[i] == marker) : (i += 1) {}
        if (marker <= 0) continue;
        const run_shape = try a.dupe(usize, x.shape);
        run_shape[0] = i - start;
        const run: Value = .{ .data = x.data[start * row_len .. i * row_len], .shape = run_shape };
        const mapped = try evaluateScope(memory, &.{function.*}, run, run);
        if (mapped.tuple != null) return error.ExpectedArray;
        const mapped_shape: []const usize = if (mapped.shape.len == 0) &.{1} else mapped.shape;
        if (output_shape) |previous| {
            if (scalar_output != (mapped.shape.len == 0)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, if (scalar_output) &.{} else previous), mapped });
            if (!std.mem.eql(usize, previous[1..], mapped_shape[1..])) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, previous), mapped });
            if (group_len != mapped_shape[0]) jagged = true;
        } else {
            output_shape = mapped_shape;
            scalar_output = mapped.shape.len == 0;
            group_len = mapped_shape[0];
        }
        groups += 1;
        try data.appendSlice(a, mapped.data);
        try offsets.append(a, offsets.items[offsets.items.len - 1] + @as(f64, @floatFromInt(mapped_shape[0])));
    }
    // Uiua returns an empty list when there are no positive groups.
    if (groups == 0) return .{ .data = &.{}, .shape = try a.dupe(usize, &.{0}) };
    if (jagged) {
        const shape = try a.dupe(usize, output_shape.?);
        shape[0] = @intFromFloat(offsets.items[offsets.items.len - 1]);
        const items = try a.alloc(Value, 2);
        items[0] = .{ .data = try data.toOwnedSlice(a), .shape = shape };
        items[1] = .{ .data = try offsets.toOwnedSlice(a), .shape = try a.dupe(usize, &.{groups + 1}) };
        return .{ .tuple = items };
    }
    if (scalar_output) return .{ .data = try data.toOwnedSlice(a), .shape = try a.dupe(usize, &.{groups}) };
    const shape = try a.alloc(usize, output_shape.?.len + 1);
    shape[0] = groups;
    shape[1] = group_len;
    @memcpy(shape[2..], output_shape.?[1..]);
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Map each row with the current accumulator. Without a separate update
/// function, the mapper returns a tuple of the next accumulator and output.
pub fn mapAccum(memory: *ReservedBumpAllocator, x: Value, initial: Value, functions: @FieldType(@import("../parser.zig").Instruction, "map_accum")) anyerror!Value {
    if (x.tuple != null) return error.ExpectedArray;
    const a = memory.allocator();
    const count = if (x.shape.len == 0) 1 else x.shape[0];
    var accumulator = initial;
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..@max(count, 1)) |i| {
        const row = try rowArgument(a, x, i);
        const result = try evaluateScope(memory, &.{functions.map.*}, accumulator, row);
        const mapped = if (functions.update == null) blk: {
            const pair = result.tuple orelse return error.ExpectedTuple;
            if (pair.len != 2) return error.WrongNumberOfArguments;
            accumulator = pair[0];
            break :blk pair[1];
        } else result;
        if (mapped.tuple != null) return error.ExpectedArray;
        if (output_shape) |shape| {
            if (!std.mem.eql(usize, shape, mapped.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), mapped });
        } else output_shape = try a.dupe(usize, mapped.shape);
        if (count != 0) try data.appendSlice(a, mapped.data);
        if (i + 1 < count) {
            if (functions.update) |update| accumulator = try evaluateScope(memory, &.{update.*}, accumulator, row);
        }
    }
    const axes: []const usize = if (x.shape.len == 0) &.{} else &.{count};
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ axes, output_shape.? }) };
}

/// Map a function over leading-axis rows, repeating single-row arguments.
/// A scalar condition selects a whole branch (any nonzero value is truthy); arrays select corresponding cells or rows.
pub fn switchValue(memory: *ReservedBumpAllocator, x: Value, condition: Value, branches: @FieldType(@import("../parser.zig").Instruction, "switch_fn")) anyerror!Value {
    if (condition.tuple != null) return error.ExpectedArray;
    if (condition.shape.len == 0) {
        const flag = condition.data[0];
        const function = if (flag != 0) branches.yes else branches.no;
        return evaluateScope(memory, &.{function.*}, x, x);
    }
    if (x.tuple != null) return error.ExpectedArray;
    if (x.shape.len != 0 and x.shape[0] != condition.shape[0]) return shapeMismatch(@src().fn_name, &.{ x, condition });
    const a = memory.allocator();
    const count = condition.shape[0];
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..@max(count, 1)) |i| {
        const result = try switchValue(memory, try rowArgument(a, x, i), try rowArgument(a, condition, i), branches);
        if (result.tuple != null) return error.ExpectedArray;
        if (output_shape) |shape| {
            if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
        } else output_shape = try a.dupe(usize, result.shape);
        if (count != 0) try data.appendSlice(a, result.data);
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, output_shape.? }) };
}

/// Call the index function, then the branch it selects, with the same arguments.
pub fn switchList(memory: *ReservedBumpAllocator, x: Value, y: Value, s: @FieldType(@import("../parser.zig").Instruction, "switch_list")) anyerror!Value {
    const second = if (s.arity == 1) x else y;
    const index = try evaluateScope(memory, &.{s.index.*}, x, second);
    if (index.tuple != null or index.shape.len != 0) {
        std.debug.print("Switch: the index function must return a scalar\n", .{});
        return error.ExpectedScalar;
    }
    const i = index.data[0];
    if (i != @floor(i) or i < 0 or i >= @as(f64, @floatFromInt(s.branches.len))) {
        std.debug.print("Switch: index {d} is not one of the {d} branches\n", .{ i, s.branches.len });
        return error.IndexOutOfBounds;
    }
    return evaluateScope(memory, &.{s.branches[@intFromFloat(i)]}, x, second);
}

/// `Piecewise [{f0 ... fn}]`: `y` is n ascending thresholds; call the function of the interval holding
/// the scalar `x` on `x`. The intervals are `(-inf, t0)`, `[t0, t1)`, ..., `[t(n-1), inf)`.
pub fn piecewise(memory: *ReservedBumpAllocator, x: Value, y: Value, functions: []const @import("../parser.zig").Instruction) anyerror!Value {
    if (x.tuple != null or x.shape.len != 0) {
        std.debug.print("Piecewise: the first argument must be a scalar, got ", .{});
        runtime.printDiagnosticValue(x);
        std.debug.print("\n", .{});
        return error.ExpectedScalar;
    }
    if (y.tuple != null or y.shape.len > 1) {
        std.debug.print("Piecewise: the thresholds must be a vector\n", .{});
        return error.ExpectedArray;
    }
    if (y.data.len + 1 != functions.len) {
        std.debug.print("Piecewise: {d} thresholds make {d} intervals, but there are {d} functions\n", .{ y.data.len, y.data.len + 1, functions.len });
        return error.WrongNumberOfArguments;
    }
    var index: usize = 0;
    for (y.data, 0..) |threshold, i| {
        if (i > 0 and threshold < y.data[i - 1]) {
            std.debug.print("Piecewise: the thresholds must be ascending\n", .{});
            return error.InvalidArgument;
        }
        if (threshold <= x.data[0]) index = i + 1;
    }
    return evaluateScope(memory, &.{functions[index]}, x, x);
}

/// Call the index function and every branch with the same arguments. The results must share a shape;
/// each element of the result is taken from the branch the index names at that position.
/// With `components` (`Where.vec`, `Where.block`, ...), the results are a frame of components and the
/// index has the frame's shape: each whole component is taken from the branch the index names.
pub fn where(memory: *ReservedBumpAllocator, x: Value, y: Value, s: @FieldType(@import("../parser.zig").Instruction, "where"), components: ?TableCells) anyerror!Value {
    const a = memory.allocator();
    const second = if (s.arity == 1) x else y;
    const index = try evaluateScope(memory, &.{s.index.*}, x, second);
    if (index.tuple != null) return error.ExpectedArray;
    const results = try a.alloc(Value, s.branches.len);
    for (s.branches, results, 0..) |branch, *result, n| {
        result.* = try evaluateScope(memory, &.{branch}, x, second);
        if (result.tuple != null) return error.ExpectedArray;
        if (n > 0 and !std.mem.eql(usize, result.shape, results[0].shape)) return shapeMismatch("Where", &.{ results[0], result.* });
    }
    const shape = results[0].shape;
    const frame_rank = if (components) |cells| switch (cells) {
        .rank => |rank| if (rank > shape.len) return shapeMismatch("Where", &.{ index, results[0] }) else shape.len - rank,
        .leading => |leading| leading,
    } else shape.len;
    if (frame_rank > shape.len or !std.mem.eql(usize, shape[0..frame_rank], index.shape)) return shapeMismatch("Where", &.{ index, results[0] });
    var size: usize = 1;
    for (shape[frame_rank..]) |dim| size *= dim;
    const data = try a.alloc(f64, results[0].data.len);
    for (index.data, 0..) |i, position| {
        if (i != @floor(i) or i < 0 or i >= @as(f64, @floatFromInt(s.branches.len))) {
            std.debug.print("Where: index {d} is not one of the {d} branches\n", .{ i, s.branches.len });
            return error.IndexOutOfBounds;
        }
        @memcpy(data[position * size ..][0..size], results[@intFromFloat(i)].data[position * size ..][0..size]);
    }
    return .{ .data = data, .shape = try a.dupe(usize, shape) };
}

/// `Switch.comp`: a monadic switch is called on each rank-`dimensions` component of `x`; a dyadic
/// one on each pair of components of `x` and `y`, whose frames broadcast like numpy. The results are stacked.
pub fn switchComponents(memory: *ReservedBumpAllocator, x: Value, y: Value, function: *const @import("../parser.zig").Instruction, dimensions: usize) anyerror!Value {
    if (function.switch_list.arity == 1) return each(memory, x, null, function, null, dimensions);
    if (x.tuple != null or y.tuple != null) return error.ExpectedArray;
    if (x.shape.len < dimensions or y.shape.len < dimensions) return error.InvalidAxis;
    const a = memory.allocator();
    const x_frame = x.shape[0 .. x.shape.len - dimensions];
    const y_frame = y.shape[0 .. y.shape.len - dimensions];
    const x_cell = x.shape[x_frame.len..];
    const y_cell = y.shape[y_frame.len..];
    var x_size: usize = 1;
    for (x_cell) |dim| x_size *= dim;
    var y_size: usize = 1;
    for (y_cell) |dim| y_size *= dim;
    var x_count: usize = 1;
    for (x_frame) |dim| x_count *= dim;
    var y_count: usize = 1;
    for (y_frame) |dim| y_count *= dim;
    // Broadcast the frames as arrays of component indices, coupled into pairs.
    const x_indices = try a.alloc(f64, x_count);
    for (x_indices, 0..) |*index, i| index.* = @floatFromInt(i);
    const y_indices = try a.alloc(f64, y_count);
    for (y_indices, 0..) |*index, i| index.* = @floatFromInt(i);
    const pairs = try @import("../primitives.zig").lookup("couple").?(a, .{ .data = x_indices, .shape = x_frame }, .{ .data = y_indices, .shape = y_frame });
    const frame = pairs.shape[0 .. pairs.shape.len - 1];
    const count = pairs.data.len / 2;
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..count) |i| {
        const xi: usize = @intFromFloat(pairs.data[2 * i]);
        const yi: usize = @intFromFloat(pairs.data[2 * i + 1]);
        const first: Value = .{ .data = x.data[xi * x_size ..][0..x_size], .shape = x_cell };
        const second: Value = .{ .data = y.data[yi * y_size ..][0..y_size], .shape = y_cell };
        const result = try switchList(memory, first, second, function.switch_list);
        if (result.tuple != null) return error.ExpectedArray;
        if (output_shape) |shape| {
            if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch("Switch", &.{ firstResult(data.items, shape), result });
        } else output_shape = try a.dupe(usize, result.shape);
        try data.appendSlice(a, result.data);
    }
    // With no components, the result components take the shape of `x`'s.
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ frame, output_shape orelse x_cell }) };
}

/// Map tuple elements or trailing array components and stack the results;
/// non-rectangular results are returned as a tuple, nested along the frame.
/// With `y`, the function is dyadic and every call receives the whole `y` as its second argument.
pub fn each(memory: *ReservedBumpAllocator, x: Value, y: ?Value, function: *const @import("../parser.zig").Instruction, fill: ?Value, dimensions: usize) anyerror!Value {
    if (functionArity(function.*) != @as(usize, if (y == null) 1 else 2)) return error.WrongNumberOfArguments;
    if (x.tuple != null) return eachItems(memory, x, y, function, fill);

    const a = memory.allocator();
    const split = x.shape.len - dimensions;
    const frame = x.shape[0..split];
    var count: usize = 1;
    for (frame) |dimension| count = try std.math.mul(usize, count, dimension);

    // Flatten the frame so each component is a contiguous row.
    const shape = try std.mem.concat(a, usize, &.{ &.{count}, x.shape[split..] });
    const stacked = try eachItems(memory, .{ .data = x.data, .shape = shape }, y, function, fill);
    if (stacked.tuple) |results| return nestTuple(a, results, frame);
    return .{ .data = stacked.data, .shape = try std.mem.concat(a, usize, &.{ frame, stacked.shape[1..] }) };
}

/// Map every element (or tuple item) and concatenate the results along their leading axis;
/// scalar results count as length-1 vectors, and ragged results are joined too.
/// With `as_tuple`, tuple results are spliced and array results kept whole, giving a tuple.
pub fn flatmap(memory: *ReservedBumpAllocator, x: Value, function: *const @import("../parser.zig").Instruction, as_tuple: bool) anyerror!Value {
    if (functionArity(function.*) != 1) return error.WrongNumberOfArguments;
    const a = memory.allocator();
    const items: Value = if (x.tuple != null) x else .{ .data = x.data, .shape = try a.dupe(usize, &.{x.data.len}) };
    if (as_tuple) {
        const count = if (items.tuple) |tuple| tuple.len else items.shape[0];
        var spliced: std.ArrayList(Value) = .empty;
        for (0..count) |i| {
            const item = if (items.tuple) |tuple| tuple[i] else try rowArgument(a, items, i);
            const result = try evaluateScope(memory, &.{function.*}, item, item);
            if (result.tuple) |tuple| try spliced.appendSlice(a, tuple) else try spliced.append(a, result);
        }
        // Give every item the lowest rank: higher-rank arrays are split into cells of that rank.
        var rank: ?usize = null;
        for (spliced.items) |item| {
            if (item.tuple == null) rank = @min(rank orelse item.shape.len, item.shape.len);
        }
        const target = rank orelse return .{ .tuple = try spliced.toOwnedSlice(a) };
        var cells: std.ArrayList(Value) = .empty;
        for (spliced.items) |item| {
            if (item.tuple != null or item.shape.len == target) {
                try cells.append(a, item);
                continue;
            }
            const cell_shape = item.shape[item.shape.len - target ..];
            var cell_count: usize = 1;
            for (item.shape[0 .. item.shape.len - target]) |dimension| cell_count *= dimension;
            var cell_len: usize = 1;
            for (cell_shape) |dimension| cell_len *= dimension;
            for (0..cell_count) |c| try cells.append(a, .{ .data = item.data[c * cell_len ..][0..cell_len], .shape = cell_shape });
        }
        return .{ .tuple = try cells.toOwnedSlice(a) };
    }
    const mapped = try eachItems(memory, items, null, function, null);
    const results = mapped.tuple orelse {
        // Stacked: merge the frame with the results' leading axis.
        if (mapped.shape.len <= 2) return .{ .data = mapped.data, .shape = try a.dupe(usize, &.{mapped.data.len}) };
        return .{ .data = mapped.data, .shape = try std.mem.concat(a, usize, &.{ &.{mapped.shape[0] * mapped.shape[1]}, mapped.shape[2..] }) };
    };
    var data: std.ArrayList(f64) = .empty;
    var length: usize = 0;
    var cell: ?[]const usize = null;
    for (results) |result| {
        if (result.tuple != null) return error.ExpectedArray;
        const rest = if (result.shape.len == 0) result.shape else result.shape[1..];
        if (cell) |expected| {
            if (!std.mem.eql(usize, expected, rest)) return error.ShapeMismatch;
        } else cell = rest;
        length += if (result.shape.len == 0) 1 else result.shape[0];
        try data.appendSlice(a, result.data);
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{length}, cell orelse &.{} }) };
}

fn eachItems(memory: *ReservedBumpAllocator, items: Value, y: ?Value, function: *const @import("../parser.zig").Instruction, fill: ?Value) anyerror!Value {
    const a = memory.allocator();
    const count = if (items.tuple) |tuple| tuple.len else items.shape[0];
    // Probe an empty array frame with one zero-filled component to learn the result shape.
    const probes = if (items.tuple != null) count else @max(count, 1);
    if (fill) |value| {
        if (value.tuple != null or value.shape.len != 0 or value.data.len != 1) return error.InvalidInput;
        const results = try a.alloc(Value, probes);
        var shape: []usize = &.{};
        for (results, 0..) |*result, i| {
            const item = if (items.tuple) |tuple| tuple[i] else try rowArgument(a, items, i);
            result.* = try evaluateScope(memory, &.{function.*}, item, y orelse item);
            if (result.tuple != null) return error.ExpectedArray;
            // Align trailing axes, promoting lower-rank results with leading ones.
            if (result.shape.len > shape.len) {
                const expanded = try a.alloc(usize, result.shape.len);
                @memset(expanded, 1);
                @memcpy(expanded[expanded.len - shape.len ..], shape);
                if (i == 0) @memcpy(expanded, result.shape);
                shape = expanded;
            }
            const offset = shape.len - result.shape.len;
            for (result.shape, 0..) |dimension, axis| shape[offset + axis] = @max(shape[offset + axis], dimension);
        }
        var cell_len: usize = 1;
        for (shape) |dimension| cell_len = try std.math.mul(usize, cell_len, dimension);
        const data = try a.alloc(f64, try std.math.mul(usize, count, cell_len));
        @memset(data, value.data[0]);
        for (results[0..count], 0..) |result, row| {
            for (result.data, 0..) |element, index| {
                var remaining = index;
                var destination: usize = 0;
                var stride: usize = 1;
                var axis = result.shape.len;
                while (axis > 0) {
                    axis -= 1;
                    destination += (remaining % result.shape[axis]) * stride;
                    remaining /= result.shape[axis];
                    stride *= shape[shape.len - result.shape.len + axis];
                }
                data[row * cell_len + destination] = element;
            }
        }
        return .{ .data = data, .shape = try std.mem.concat(a, usize, &.{ &.{count}, shape }) };
    }
    const results = try a.alloc(Value, probes);
    var rectangular = true;
    var data: std.ArrayList(f64) = .empty;
    for (results, 0..) |*result, i| {
        const item = if (items.tuple) |tuple| tuple[i] else try rowArgument(a, items, i);
        result.* = try evaluateScope(memory, &.{function.*}, item, y orelse item);
        if (result.tuple != null or (i > 0 and !std.mem.eql(usize, results[0].shape, result.shape))) rectangular = false;
        if (rectangular and i < count) try data.appendSlice(a, result.data);
    }
    if (!rectangular) return .{ .tuple = results[0..count] };
    const shape: []const usize = if (results.len == 0) &.{} else results[0].shape;
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, shape }) };
}

/// Group a flat list of results into nested tuples following the frame axes.
fn nestTuple(a: std.mem.Allocator, results: []const Value, frame: []const usize) !Value {
    if (frame.len <= 1) return .{ .tuple = results };
    const groups = try a.alloc(Value, frame[0]);
    const group_len = if (frame[0] == 0) 0 else results.len / frame[0];
    for (groups, 0..) |*group, i| group.* = try nestTuple(a, results[i * group_len .. (i + 1) * group_len], frame[1..]);
    return .{ .tuple = groups };
}

pub fn rows(memory: *ReservedBumpAllocator, x: Value, y: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    const arity = functionArity(function.*) orelse return error.WrongNumberOfArguments;
    if (arity != 1 and arity != 2) return error.WrongNumberOfArguments;
    if (x.tuple != null or (arity == 2 and y.tuple != null)) return error.ExpectedArray;
    const right = if (arity == 1) x else y;
    if (x.shape.len == 0 and right.shape.len == 0)
        return evaluateScope(memory, &.{function.*}, x, right);
    const nx = if (x.shape.len == 0) 1 else x.shape[0];
    const ny = if (right.shape.len == 0) 1 else right.shape[0];
    if (nx != ny and nx != 1 and ny != 1) return shapeMismatch(@src().fn_name, &.{ x, right });
    const count = if (nx == 1) ny else nx;
    const a = memory.allocator();
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..@max(count, 1)) |i| {
        const first = try rowArgument(a, x, i);
        const second = if (arity == 1) first else try rowArgument(a, right, i);
        const result = try evaluateScope(memory, &.{function.*}, first, second);
        if (result.tuple != null) return error.ExpectedArray;
        if (output_shape) |shape| {
            if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
        } else output_shape = try a.dupe(usize, result.shape);
        if (count != 0) try data.appendSlice(a, result.data);
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, output_shape.? }) };
}

/// Apply a dyadic function to every pair of leading-axis rows, as in Uiua.
pub fn tableRows(memory: *ReservedBumpAllocator, x: Value, y: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    return table(memory, x, y, function, .{ .leading = 1 });
}

/// How `Table` splits an argument: into rank-`rank` cells (`Table.vec`), or along its leading axes (`Table`, `Table.cell`).
pub const TableCells = union(enum) { rank: usize, leading: usize };

const TableFrame = struct { cells: std.ArrayList(Value) = .empty, frame: std.ArrayList(usize) = .empty };

/// Split `value` into the cells `Table` pairs up. A tuple is a leading axis of its items: plain
/// `Table` takes the items whole, and a component splits each item, whose frames must agree.
fn tableCells(a: std.mem.Allocator, value: Value, cells: TableCells, out: *TableFrame) !void {
    if (value.tuple) |items| {
        try out.frame.append(a, items.len);
        const leading_items = cells == .leading and cells.leading <= 1;
        if (leading_items) return out.cells.appendSlice(a, items);
        const next: TableCells = if (cells == .leading) .{ .leading = cells.leading - 1 } else cells;
        var item_frame: ?[]const usize = null;
        for (items) |item| {
            var inner: TableFrame = .{};
            try tableCells(a, item, next, &inner);
            if (item_frame) |expected| {
                if (!std.mem.eql(usize, expected, inner.frame.items)) return shapeMismatch("Table", &.{ items[0], item });
            } else item_frame = inner.frame.items;
            try out.cells.appendSlice(a, inner.cells.items);
        }
        return out.frame.appendSlice(a, item_frame orelse &.{});
    }
    const frame_rank = switch (cells) {
        .rank => |rank| if (value.shape.len < rank) return error.InvalidAxis else value.shape.len - rank,
        // A scalar is a single row with no frame axis.
        .leading => |leading| @min(leading, value.shape.len),
    };
    const frame = value.shape[0..frame_rank];
    const cell_shape = value.shape[frame_rank..];
    var count: usize = 1;
    for (frame) |dimension| count = try std.math.mul(usize, count, dimension);
    var width: usize = 1;
    for (cell_shape) |dimension| width = try std.math.mul(usize, width, dimension);
    try out.frame.appendSlice(a, frame);
    for (0..count) |i| try out.cells.append(a, .{ .data = value.data[i * width ..][0..width], .shape = cell_shape });
}

/// Apply `function` to every pairing of a cell of `x` with a cell of `y`. The result's shape is
/// x's frame, then y's frame, then the shape every call returns.
pub fn table(memory: *ReservedBumpAllocator, x: Value, y: Value, function: *const @import("../parser.zig").Instruction, cells: TableCells) anyerror!Value {
    if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
    const a = memory.allocator();
    var xs: TableFrame = .{};
    var ys: TableFrame = .{};
    try tableCells(a, x, cells, &xs);
    try tableCells(a, y, cells, &ys);
    const nx = xs.cells.items.len;
    const ny = ys.cells.items.len;
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..nx * ny) |i| {
        const result = try evaluateScope(memory, &.{function.*}, xs.cells.items[i / ny], ys.cells.items[i % ny]);
        if (result.tuple != null) return error.ExpectedArray;
        if (output_shape) |shape| {
            if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
        } else {
            output_shape = try a.dupe(usize, result.shape);
        }
        try data.appendSlice(a, result.data);
    }
    // With no pairs, call once on fill cells to learn the result shape.
    if (output_shape == null) {
        const first = if (nx > 0) xs.cells.items[0] else try emptyTableCell(a, x, cells);
        const second = if (ny > 0) ys.cells.items[0] else try emptyTableCell(a, y, cells);
        const result = try evaluateScope(memory, &.{function.*}, first, second);
        if (result.tuple != null) return error.ExpectedArray;
        output_shape = try a.dupe(usize, result.shape);
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ xs.frame.items, ys.frame.items, output_shape.? }) };
}

/// A zero cell standing in for the cells of an empty argument.
fn emptyTableCell(a: std.mem.Allocator, value: Value, cells: TableCells) !Value {
    if (value.tuple != null) return .{};
    const frame_rank = switch (cells) {
        .rank => |rank| value.shape.len - rank,
        .leading => |leading| @min(leading, value.shape.len),
    };
    const shape = value.shape[frame_rank..];
    var width: usize = 1;
    for (shape) |dimension| width *= dimension;
    const data = try a.alloc(f64, width);
    @memset(data, 0);
    return .{ .data = data, .shape = shape };
}

pub fn rowArgument(a: std.mem.Allocator, value: Value, index: usize) !Value {
    if (value.shape.len == 0) return value;
    const shape = value.shape[1..];
    var width: usize = 1;
    for (shape) |dimension| width = try std.math.mul(usize, width, dimension);
    if (value.shape[0] == 0) {
        const data = try a.alloc(f64, width);
        @memset(data, 0);
        return .{ .data = data, .shape = shape };
    }
    const start = (if (value.shape[0] == 1) 0 else index) * width;
    return .{ .data = value.data[start..][0..width], .shape = shape };
}

/// A closed set of scalar monoids with known identities.
pub fn monoidIdentity(function: *const @import("../parser.zig").Instruction) ?f64 {
    if (function.* != .primitive) return null;
    const name = function.primitive;
    if (std.mem.eql(u8, name, "add") or std.mem.eql(u8, name, "or")) return 0;
    if (std.mem.eql(u8, name, "mul") or std.mem.eql(u8, name, "multiply") or std.mem.eql(u8, name, "and")) return 1;
    if (std.mem.eql(u8, name, "min")) return std.math.inf(f64);
    if (std.mem.eql(u8, name, "max") or std.mem.eql(u8, name, "maximum")) return -std.math.inf(f64);
    return null;
}

/// Empty partials preserve their input; reductions yield one identity per cell.
pub fn emptyMonoidFold(memory: *ReservedBumpAllocator, x: Value, function: *const @import("../parser.zig").Instruction, axis: usize, final_only: bool) anyerror!Value {
    if (!final_only) return x;
    const identity = monoidIdentity(function) orelse return error.EmptyArray;
    const a = memory.allocator();
    const cell_shape = x.shape[axis + 1 ..];
    var cell_size: usize = 1;
    for (cell_shape) |dimension| cell_size = try std.math.mul(usize, cell_size, dimension);
    const data = try a.alloc(f64, cell_size);
    @memset(data, identity);
    return seededFold(memory, x, .{ .data = data, .shape = cell_shape }, function, axis, final_only, false, true, false);
}

pub fn mapScan(memory: *ReservedBumpAllocator, x: Value, operation: @import("../parser.zig").Instruction, dimensions: usize) anyerror!Value {
    if (x.tuple != null) return error.ExpectedArray;
    const input = if (x.shape.len == 0) Value{ .data = x.data, .shape = &.{1} } else x;
    if (dimensions >= input.shape.len) return error.InvalidComponent;
    const axis = input.shape.len - dimensions - 1;
    const final_only = operation == .map_fold;
    const identity: Value = .{ .data = &.{if (final_only) operation.map_fold.identity else operation.map_scan.identity} };
    const function = if (final_only) operation.map_fold.function else operation.map_scan.function;
    var result = try seededFoldImpl(memory, input, identity, function, axis, final_only, false, false, true, false);
    if (x.shape.len == 0 and !final_only) result.shape = result.shape[1..];
    return result;
}

/// Only bare boolean primitives can bypass operand evaluation.
pub fn booleanOp(function: *const @import("../parser.zig").Instruction) ?bool {
    if (function.* != .primitive) return null;
    if (std.mem.eql(u8, function.primitive, "or")) return true;
    if (std.mem.eql(u8, function.primitive, "and")) return false;
    return null;
}

/// Recognize a d combinator whose unchanged left argument is the accumulator.
pub fn booleanD(function: *const @import("../parser.zig").Instruction) ?bool {
    if (function.* != .scope) return null;
    const scope = function.scope;
    if (scope.parameters.len != 0 or scope.default_arguments != null) return null;
    const body = scope.instructions;
    if (body.len == 1) return booleanD(&body[0]);
    if (body.len < 3 or body[body.len - 2] != .combinator or body[body.len - 2].combinator.kind != .d) return null;
    for (body) |instruction| {
        if (instruction == .combinator and instruction.combinator.yeild) return null;
    }
    return booleanOp(&body[body.len - 1]);
}

pub fn booleanAbsorbed(is_or: ?bool, accumulator: Value) bool {
    const op = is_or orelse return false;
    if (accumulator.tuple != null) return false;
    for (accumulator.data) |value| if (value != @as(f64, if (op) 1 else 0)) return false;
    return true;
}

/// Fold each scalar lane independently, stopping input reads at its absorbing value.
pub fn booleanFold(a: std.mem.Allocator, x: Value, seed: ?Value, axis: usize, final_only: bool, exclusive: bool, include_seed: bool, is_or: bool) !Value {
    const width = x.shape[axis];
    var lanes: usize = 1;
    for (x.shape[axis + 1 ..]) |dim| lanes *= dim;
    var count: usize = 1;
    for (x.shape[0..axis]) |dim| count *= dim;
    const output_width = if (final_only) 1 else width + @as(usize, @intFromBool(include_seed and !exclusive));
    const shape = try a.alloc(usize, x.shape.len - @as(usize, @intFromBool(final_only)));
    @memcpy(shape[0..axis], x.shape[0..axis]);
    if (final_only) {
        @memcpy(shape[axis..], x.shape[axis + 1 ..]);
    } else {
        shape[axis] = output_width;
        @memcpy(shape[axis + 1 ..], x.shape[axis + 1 ..]);
    }
    const data = try a.alloc(f64, count * output_width * lanes);
    const absorbing: f64 = if (is_or) 1 else 0;
    for (0..count) |row| {
        for (0..lanes) |lane| {
            var acc = if (seed) |initial| initial.data[lane] else x.data[row * width * lanes + lane];
            const out = row * output_width * lanes + lane;
            if (!final_only and output_width > 0 and (seed == null or include_seed)) data[out] = acc;
            const begin: usize = if (seed != null) 0 else 1;
            const end = width - @as(usize, @intFromBool(exclusive and width > 0));
            var column = begin;
            while (column < end) : (column += 1) {
                if (acc == absorbing) break;
                const next = x.data[(row * width + column) * lanes + lane];
                acc = @floatFromInt(@intFromBool(if (is_or) acc != 0 or next != 0 else acc != 0 and next != 0));
                if (!final_only) data[out + (column + @as(usize, @intFromBool(include_seed))) * lanes] = acc;
            }
            if (final_only) {
                data[out] = acc;
            } else {
                while (column < end) : (column += 1) data[out + (column + @as(usize, @intFromBool(include_seed))) * lanes] = acc;
            }
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Seeded folds keep accumulator values independent of input cell shape.
pub fn seededFold(memory: *ReservedBumpAllocator, x: Value, seed: Value, function: *const @import("../parser.zig").Instruction, axis: usize, final_only: bool, exclusive: bool, include_seed: bool, transform: bool) anyerror!Value {
    return seededFoldImpl(memory, x, seed, function, axis, final_only, exclusive, include_seed, false, transform);
}

// Mapped reductions learn the accumulator shape from the first mapped cell, independently
// of the input cell shape. Ordinary seeded folds retain their explicit seed shape.
fn seededFoldImpl(memory: *ReservedBumpAllocator, x: Value, seed: Value, function: *const @import("../parser.zig").Instruction, axis: usize, final_only: bool, exclusive: bool, include_seed: bool, mapped: bool, transform: bool) anyerror!Value {
    if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
    if (x.tuple != null or seed.tuple != null) return error.ExpectedArray;
    const a = memory.allocator();
    const cell_shape = x.shape[axis + 1 ..];
    if (std.mem.eql(usize, seed.shape, cell_shape)) {
        if (booleanOp(function)) |is_or| return booleanFold(a, x, seed, axis, final_only, exclusive, include_seed or exclusive, is_or);
    }
    var cell_size: usize = 1;
    for (cell_shape) |dim| cell_size *= dim;
    var count: usize = 1;
    for (x.shape[0..axis]) |dim| count *= dim;
    const width = x.shape[axis];
    const output_width = if (final_only) 1 else width + @as(usize, if (include_seed and !exclusive) 1 else 0);
    var data: std.ArrayList(f64) = .empty;
    var result_shape: ?[]const usize = if (final_only or mapped) null else seed.shape;
    for (0..count) |i| {
        var accumulator = if (final_only) seed else Value{ .data = try a.dupe(f64, seed.data), .shape = seed.shape };
        const lane_checkpoint = memory.checkpoint();
        for (0..width) |j| {
            if (final_only and booleanAbsorbed(booleanD(function), accumulator)) break;
            if (!final_only and (exclusive or (include_seed and j == 0))) try data.appendSlice(a, accumulator.data);
            const checkpoint = memory.checkpoint();
            if (!booleanAbsorbed(booleanD(function), accumulator) and !(exclusive and j + 1 == width)) {
                const next: Value = .{ .data = x.data[(i * width + j) * cell_size ..][0..cell_size], .shape = cell_shape };
                const result = try evaluateScope(memory, &.{function.*}, accumulator, next);
                if (final_only) {
                    // Accumulate keeps the accumulator shape (a mapped fold's first step may set it); Transform may change it.
                    if (result.tuple != null) return error.ExpectedArray;
                    if (!transform and !(mapped and j == 0) and !std.mem.eql(usize, result.shape, accumulator.shape))
                        return shapeMismatch("accumulator changed shape in " ++ @src().fn_name, &.{ accumulator, result });
                    accumulator = try @import("../memory.zig").ReturnImpl(memory, lane_checkpoint, result);
                } else {
                    if (result.tuple != null) return error.ExpectedArray;
                    if (mapped and j == 0) {
                        if (result_shape) |expected| {
                            if (!std.mem.eql(usize, expected, result.shape)) return error.ShapeMismatch;
                        }
                        accumulator = try @import("../memory.zig").ReturnImpl(memory, checkpoint, result);
                        result_shape = accumulator.shape;
                    } else {
                        if (!std.mem.eql(usize, result.shape, accumulator.shape) or result.data.len != accumulator.data.len) return error.ShapeMismatch;
                        @memcpy(@constCast(accumulator.data), result.data);
                        memory.restore(checkpoint);
                    }
                }
            }
            if (accumulator.tuple != null) return error.ExpectedArray;
            if (!final_only) {
                if (!std.mem.eql(usize, accumulator.shape, result_shape orelse seed.shape)) return error.ShapeMismatch;
                if (!exclusive) try data.appendSlice(a, accumulator.data);
            }
        }
        if (final_only) {
            if (result_shape) |expected| {
                if (!std.mem.eql(usize, expected, accumulator.shape)) return error.ShapeMismatch;
            } else result_shape = accumulator.shape;
            try data.appendSlice(a, accumulator.data);
        } else if (width == 0 and include_seed and !exclusive) try data.appendSlice(a, seed.data);
    }
    const trailing_shape = result_shape orelse seed.shape;
    const shape = if (final_only)
        try std.mem.concat(a, usize, &.{ x.shape[0..axis], trailing_shape })
    else
        try std.mem.concat(a, usize, &.{ x.shape[0..axis], &.{output_width}, trailing_shape });
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// Left prefixes along each innermost vector, optionally starting from a seed.
pub fn scan(memory: *ReservedBumpAllocator, x: Value, seed: ?Value, function: *const @import("../parser.zig").Instruction, exclusive: bool) anyerror!Value {
    if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
    if (x.tuple != null) return error.ExpectedArray;
    if (seed) |initial| {
        const input = if (x.shape.len == 0) Value{ .data = x.data, .shape = &.{1} } else x;
        var result = try seededFold(memory, input, initial, function, input.shape.len - 1, false, exclusive, false, false);
        if (x.shape.len == 0) result.shape = result.shape[1..];
        return result;
    } else if (x.shape.len > 0 and x.shape[x.shape.len - 1] == 0) {
        return emptyMonoidFold(memory, x, function, x.shape.len - 1, false);
    }
    if (booleanOp(function)) |is_or| {
        const input = if (x.shape.len == 0) Value{ .data = x.data, .shape = &.{1} } else x;
        var result = try booleanFold(memory.allocator(), input, seed, input.shape.len - 1, false, exclusive, exclusive, is_or);
        if (x.shape.len == 0) result.shape = x.shape;
        return result;
    }
    const a = memory.allocator();
    const data = try a.dupe(f64, x.data);
    const shape = try a.dupe(usize, x.shape);
    const width = if (shape.len == 0) 1 else shape[shape.len - 1];
    if (width == 0) return .{ .data = data, .shape = shape };
    for (0..data.len / width) |row| {
        const start = row * width;
        var accumulator = if (seed) |initial| initial.data[0] else data[start];
        for (if (seed != null) @as(usize, 0) else 1..width) |column| {
            if (exclusive) data[start + column] = accumulator;
            if (exclusive and column + 1 == width) break;
            if (booleanAbsorbed(booleanD(function), .{ .data = (&accumulator)[0..1] })) {
                @memset(data[start + column .. start + width], accumulator);
                break;
            }
            const checkpoint = memory.checkpoint();
            const acc: Value = .{ .data = (&accumulator)[0..1] };
            const next: Value = .{ .data = x.data[start + column ..][0..1] };
            const result = try evaluateScope(memory, &.{function.*}, acc, next);
            if (result.tuple != null or result.shape.len != 0 or result.data.len != 1) return shapeMismatch("scalar result required in " ++ @src().fn_name, &.{ acc, result });
            accumulator = result.data[0];
            if (!exclusive) data[start + column] = accumulator;
            memory.restore(checkpoint);
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Left fold independently along each trailing-axis vector.
/// `Monadicfold,seed f`: fold `f` over the items of a tuple or the rows of an array, keeping a list of
/// states that starts as `seeds` (rank at least 1; its rows are the states). Each step calls `f state item` for every state and concatenates the
/// results: a result of a state's shape is one state, one rank higher is a list of states (possibly empty).
/// Returns the final states, shape `{n}` ++ the state shape.
pub fn monadicFold(memory: *ReservedBumpAllocator, x: Value, seeds: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
    if (seeds.tuple != null) return error.ExpectedArray;
    if (seeds.shape.len == 0) {
        std.debug.print("Monadicfold: the seed must be a list of states, e.g. Monadicfold,[0] rather than Monadicfold,0\n", .{});
        return error.ExpectedArray;
    }
    const a = memory.allocator();
    const state_shape = seeds.shape[1..];
    var state_size: usize = 1;
    for (state_shape) |dimension| state_size *= dimension;
    var states = seeds;
    const items: Value = if (x.tuple != null or x.shape.len > 0) x else .{ .data = x.data, .shape = try a.dupe(usize, &.{1}) };
    const count = if (items.tuple) |tuple| tuple.len else items.shape[0];
    for (0..count) |i| {
        const checkpoint = memory.checkpoint();
        const item = if (items.tuple) |tuple| tuple[i] else try rowArgument(a, items, i);
        var data: std.ArrayList(f64) = .empty;
        var length: usize = 0;
        for (0..states.shape[0]) |s| {
            const state: Value = .{ .data = states.data[s * state_size ..][0..state_size], .shape = state_shape };
            const result = try evaluateScope(memory, &.{function.*}, state, item);
            if (result.tuple != null) return error.ExpectedArray;
            if (std.mem.eql(usize, result.shape, state_shape)) {
                length += 1;
            } else if (result.shape.len == state_shape.len + 1 and std.mem.eql(usize, result.shape[1..], state_shape)) {
                length += result.shape[0];
            } else return shapeMismatch("Monadicfold: f must return a state or a list of states", &.{ state, result });
            try data.appendSlice(a, result.data);
        }
        const next: Value = .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{length}, state_shape }) };
        states = try @import("../memory.zig").ReturnImpl(memory, checkpoint, next);
    }
    return states;
}

pub fn reduce(memory: *ReservedBumpAllocator, x: Value, seed: ?Value, function: *const @import("../parser.zig").Instruction, transform: bool) anyerror!Value {
    if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
    // Tuples fold left over their items, e.g. Reduce join concatenates them.
    if (x.tuple) |items| {
        if (items.len == 0) return seed orelse error.EmptyArray;
        var accumulator = seed orelse items[0];
        for (items[if (seed != null) 0 else 1..]) |item| accumulator = try evaluateScope(memory, &.{function.*}, accumulator, item);
        return accumulator;
    }
    if (seed) |initial| {
        const input = if (x.shape.len == 0) Value{ .data = x.data, .shape = &.{1} } else x;
        return seededFold(memory, input, initial, function, input.shape.len - 1, true, false, false, transform);
    } else if (x.shape.len > 0 and x.shape[x.shape.len - 1] == 0) {
        return emptyMonoidFold(memory, x, function, x.shape.len - 1, true);
    }
    if (booleanOp(function)) |is_or| {
        const input = if (x.shape.len == 0) Value{ .data = x.data, .shape = &.{1} } else x;
        return booleanFold(memory.allocator(), input, seed, input.shape.len - 1, true, false, false, is_or);
    }
    if (x.shape.len == 0) {
        if (seed) |initial| {
            if (booleanAbsorbed(booleanD(function), initial)) return initial;
            const result = try evaluateScope(memory, &.{function.*}, initial, x);
            if (result.tuple != null or result.shape.len != 0 or result.data.len != 1) return error.ExpectedScalar;
            return result;
        }
        return x;
    }
    const a = memory.allocator();
    const shape = x.shape[0 .. x.shape.len - 1];
    const width = x.shape[x.shape.len - 1];
    var count: usize = 1;
    for (shape) |dimension| count = try std.math.mul(usize, count, dimension);
    const data = try a.alloc(f64, count);
    for (0..count) |row| {
        const start = row * width;
        data[row] = if (seed) |initial| initial.data[0] else x.data[start];
        for (if (seed != null) @as(usize, 0) else 1..width) |column| {
            if (booleanAbsorbed(booleanD(function), .{ .data = data[row..][0..1] })) break;
            const checkpoint = memory.checkpoint();
            const acc: Value = .{ .data = data[row..][0..1] };
            const next: Value = .{ .data = x.data[start + column ..][0..1] };
            const result = try evaluateScope(memory, &.{function.*}, acc, next);
            if (result.tuple != null or result.shape.len != 0 or result.data.len != 1) return shapeMismatch("scalar result required in " ++ @src().fn_name, &.{ acc, result });
            data[row] = result.data[0];
            memory.restore(checkpoint);
        }
    }
    return .{ .data = data, .shape = shape };
}

/// Scalar window sizes traverse the leading axis. Dyadic operands receive adjacent rows.
pub fn stencil(memory: *ReservedBumpAllocator, x: Value, y: Value, st: @FieldType(@import("../parser.zig").Instruction, "stencil")) anyerror!Value {
    if (x.tuple != null or x.shape.len == 0) return error.ExpectedArray;
    const arity = functionArity(st.function.*) orelse return error.WrongNumberOfArguments;
    if (arity != 1 and arity != 2) return error.WrongNumberOfArguments;
    const size = y;
    if (size.tuple != null) return error.InvalidWindowSize;
    if (size.shape.len == 1 or size.shape.len == 2) {
        if (arity != 1) return error.WrongNumberOfArguments;
        return stencilWindows(memory, x, size, st.function);
    }
    if (size.shape.len != 0 or size.data.len != 1) return error.InvalidWindowSize;
    const n = size.data[0];
    if (!std.math.isFinite(n) or n < 1 or @trunc(n) != n or n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidWindowSize;
    const width: usize = @intFromFloat(n);
    if (arity == 2 and width != 2) return error.WrongNumberOfArguments;
    const a = memory.allocator();
    const count = if (width > x.shape[0]) 0 else x.shape[0] - width + 1;
    var row_len: usize = 1;
    for (x.shape[1..]) |dimension| row_len = try std.math.mul(usize, row_len, dimension);
    const window_len = try std.math.mul(usize, width, row_len);
    const window_shape = try a.dupe(usize, x.shape);
    window_shape[0] = width;
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..count) |i| {
        const first: Value = if (arity == 2)
            .{ .data = x.data[i * row_len ..][0..row_len], .shape = x.shape[1..] }
        else
            .{ .data = x.data[i * row_len ..][0..window_len], .shape = window_shape };
        const second: Value = if (arity == 2)
            .{ .data = x.data[(i + 1) * row_len ..][0..row_len], .shape = x.shape[1..] }
        else
            first;
        const result = try evaluateScope(memory, &.{st.function.*}, first, second);
        if (result.tuple != null) return error.ExpectedArray;
        if (output_shape) |shape| {
            if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
        }
        if (output_shape == null) output_shape = try a.dupe(usize, result.shape);
        try data.appendSlice(a, result.data);
    }
    // Infer the result shape on a prototype window for empty output.
    if (output_shape == null) {
        const prototype_data = try a.alloc(f64, window_len);
        @memset(prototype_data, 0);
        const first: Value = .{ .data = if (arity == 2) prototype_data[0..row_len] else prototype_data, .shape = if (arity == 2) x.shape[1..] else window_shape };
        const result = try evaluateScope(memory, &.{st.function.*}, first, first);
        if (result.tuple != null) return error.ExpectedArray;
        output_shape = result.shape;
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, output_shape.? }) };
}

/// Multidimensional windows, the inverse of `Overlap`: `y` is a vector of `d` sizes `[w1..wd]` (stride 1),
/// or a matrix `[sizes strides]` of shape `{1,d}` or `{2,d}` (strides default to the sizes).
/// Windows span the trailing `d` axes of `x`, and leading axes are a frame: the result is
/// frame ++ `{n1..nd}` ++ the shape of `f` on a window `{w1..wd}`, where `ni = (xi - wi) / si + 1`.
/// `Stencil,[3_3 2_2] id` on shape `{2,13,13}` is shape `{2,6,6,3,3}`.
fn stencilWindows(memory: *ReservedBumpAllocator, x: Value, y: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    const d = y.shape[y.shape.len - 1];
    const size_rows: usize = if (y.shape.len == 2) y.shape[0] else 0;
    if (y.shape.len == 2 and (size_rows == 0 or size_rows > 2)) return error.InvalidWindowSize;
    if (d == 0 or d > x.shape.len) return error.InvalidWindowSize;
    const a = memory.allocator();
    const sizes = try a.alloc(usize, d);
    const strides = try a.alloc(usize, d);
    for (sizes, strides, 0..) |*w, *s, i| {
        w.* = natural(y.data[i]) catch return error.InvalidWindowSize;
        if (w.* == 0) return error.InvalidWindowSize;
        s.* = if (size_rows == 2) natural(y.data[d + i]) catch return error.InvalidStride else if (size_rows == 1) w.* else 1;
        if (s.* == 0) return error.InvalidStride;
    }
    const frame = x.shape[0 .. x.shape.len - d];
    const axes = x.shape[frame.len..];
    var frame_count: usize = 1;
    for (frame) |f| frame_count = try std.math.mul(usize, frame_count, f);
    var cell_len: usize = 1;
    for (axes) |n| cell_len = try std.math.mul(usize, cell_len, n);
    const counts = try a.alloc(usize, d);
    var window_count: usize = 1;
    for (counts, sizes, strides, axes) |*n, w, s, len| {
        n.* = if (w > len) 0 else (len - w) / s + 1;
        window_count = try std.math.mul(usize, window_count, n.*);
    }
    var window_len: usize = 1;
    for (sizes) |w| window_len = try std.math.mul(usize, window_len, w);
    // Row-major element strides of the window axes within one frame cell.
    const axis_strides = try a.alloc(usize, d);
    var acc: usize = 1;
    var axis = d;
    while (axis > 0) {
        axis -= 1;
        axis_strides[axis] = acc;
        acc *= axes[axis];
    }
    const window = try a.alloc(f64, window_len);
    const position = try a.alloc(usize, d);
    const offset = try a.alloc(usize, d);
    var data: std.ArrayList(f64) = .empty;
    var output_shape: ?[]const usize = null;
    for (0..frame_count) |f| {
        const cell = x.data[f * cell_len ..][0..cell_len];
        @memset(position, 0);
        for (0..window_count) |_| {
            @memset(offset, 0);
            for (window) |*element| {
                var index: usize = 0;
                for (position, offset, strides, axis_strides) |p, o, s, e| index += (p * s + o) * e;
                element.* = cell[index];
                var i = d;
                while (i > 0) {
                    i -= 1;
                    offset[i] += 1;
                    if (offset[i] < sizes[i]) break;
                    offset[i] = 0;
                }
            }
            const argument: Value = .{ .data = window, .shape = sizes };
            const result = try evaluateScope(memory, &.{function.*}, argument, argument);
            if (result.tuple != null) return error.ExpectedArray;
            if (output_shape) |shape| {
                if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
            }
            if (output_shape == null) output_shape = try a.dupe(usize, result.shape);
            try data.appendSlice(a, result.data);
            var i = d;
            while (i > 0) {
                i -= 1;
                position[i] += 1;
                if (position[i] < counts[i]) break;
                position[i] = 0;
            }
        }
    }
    // Infer the result shape on a prototype window for empty output.
    if (output_shape == null) {
        @memset(window, 0);
        const argument: Value = .{ .data = window, .shape = sizes };
        const result = try evaluateScope(memory, &.{function.*}, argument, argument);
        if (result.tuple != null) return error.ExpectedArray;
        output_shape = result.shape;
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ frame, counts, output_shape.? }) };
}

/// Overlap-add, the inverse of `Stencil`. `y` is a vector of `d` positive strides, one per window axis.
/// The trailing `2d` axes `{n1..nd, w1..wd}` of `x` hold a window of shape `{w1..wd}` at each position `{i1..id}`,
/// placed at `{i1*s1..id*sd}`; the result `{(n1-1)*s1+w1 .. (nd-1)*sd+wd}` folds the elements that land on each cell
/// left to right, in the order of the windows: `Overlap,[1] mul` on `[2_3 5_7]` is `[2 15 7]`.
/// Cells no window covers are 0. Leading axes are a frame.
pub fn overlap(memory: *ReservedBumpAllocator, x: Value, y: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
    if (x.tuple != null) return error.ExpectedArray;
    if (y.tuple != null or y.shape.len != 1 or y.data.len == 0) return error.InvalidStride;
    const d = y.data.len;
    if (x.shape.len < 2 * d) return error.NotImplemented;
    const a = memory.allocator();
    const strides = try a.alloc(usize, d);
    for (strides, y.data) |*s, v| {
        if (!std.math.isFinite(v) or v < 1 or @trunc(v) != v or v >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidStride;
        s.* = @intFromFloat(v);
    }
    const frame = x.shape[0 .. x.shape.len - 2 * d];
    const counts = x.shape[frame.len..][0..d];
    const widths = x.shape[frame.len + d ..];
    const cell_shape = try a.alloc(usize, d);
    var empty = false;
    for (counts, widths) |n, w| empty = empty or n == 0 or w == 0;
    for (cell_shape, counts, widths, strides) |*c, n, w, s| c.* = if (empty) 0 else try std.math.add(usize, try std.math.mul(usize, n - 1, s), w);
    var frame_count: usize = 1;
    for (frame) |f| frame_count = try std.math.mul(usize, frame_count, f);
    var input_len: usize = 1;
    for (x.shape[frame.len..]) |s| input_len = try std.math.mul(usize, input_len, s);
    var output_len: usize = 1;
    for (cell_shape) |s| output_len = try std.math.mul(usize, output_len, s);
    const data = try a.alloc(f64, try std.math.mul(usize, frame_count, output_len));
    @memset(data, 0);
    const filled = try a.alloc(bool, data.len);
    @memset(filled, false);
    // Odometers over the window position and the offset within the window.
    const position = try a.alloc(usize, d);
    const offset = try a.alloc(usize, d);
    for (0..frame_count) |f| {
        const out = data[f * output_len ..][0..output_len];
        const set = filled[f * output_len ..][0..output_len];
        @memset(position, 0);
        @memset(offset, 0);
        for (x.data[f * input_len ..][0..input_len]) |element| {
            var cell: usize = 0;
            for (cell_shape, position, offset, strides) |c, p, o, s| cell = cell * c + p * s + o;
            if (set[cell]) {
                const checkpoint = memory.checkpoint();
                const acc: Value = .{ .data = out[cell..][0..1] };
                const next: Value = .{ .data = (&element)[0..1] };
                const result = try evaluateScope(memory, &.{function.*}, acc, next);
                if (result.tuple != null or result.shape.len != 0 or result.data.len != 1) return shapeMismatch("scalar result required in " ++ @src().fn_name, &.{ acc, result });
                out[cell] = result.data[0];
                memory.restore(checkpoint);
            } else {
                out[cell] = element;
                set[cell] = true;
            }
            var axis = 2 * d;
            while (axis > 0) {
                axis -= 1;
                const digit = if (axis < d) &position[axis] else &offset[axis - d];
                digit.* += 1;
                if (digit.* < (if (axis < d) counts[axis] else widths[axis - d])) break;
                digit.* = 0;
            }
        }
    }
    return .{ .data = data, .shape = try std.mem.concat(a, usize, &.{ frame, cell_shape }) };
}

fn natural(n: f64) !usize {
    if (!std.math.isFinite(n) or n < 0 or @trunc(n) != n or n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
    return @intFromFloat(n);
}

/// Select pairs by index predicate and apply a dyadic function to their elements.
/// Apply independently within rows of multidimensional arrays.
pub fn tuples(memory: *ReservedBumpAllocator, x: Value, y: Value, t: @FieldType(@import("../parser.zig").Instruction, "tuples"), dimensions: usize) anyerror!Value {
    if (x.tuple != null) return error.ExpectedArray;
    const a = memory.allocator();
    if (x.shape.len > dimensions + 1) {
        const count = x.shape[0];
        var data: std.ArrayList(f64) = .empty;
        var output_shape: ?[]const usize = null;
        for (0..@max(count, 1)) |i| {
            const row = try rowArgument(a, x, i);
            const result = try tuples(memory, row, y, t, dimensions);
            if (output_shape) |shape| {
                if (!std.mem.eql(usize, shape, result.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), result });
            } else output_shape = try a.dupe(usize, result.shape);
            if (count != 0) try data.appendSlice(a, result.data);
        }
        return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, output_shape.? }) };
    }
    const f = t.predicate;
    if (y.tuple != null or y.shape.len != 0 or y.data.len != 1) return error.InvalidInput;
    const scalar = x.shape.len == 0;
    const n = if (scalar) try natural(x.data[0]) else x.shape[0];
    const size = y.data[0];
    const k = if (size == std.math.inf(f64)) n else if (size < 0) n -| try natural(-size) else try natural(size);
    const increasing = f.* == .primitive and (std.mem.eql(u8, f.primitive, "less") or std.mem.eql(u8, f.primitive, "less than"));
    if (increasing and scalar) {
        var combinations: f64 = if (k > n) 0 else 1;
        if (k <= n) {
            for (0..@min(k, n - k)) |i| combinations *= @as(f64, @floatFromInt(n - i)) / @as(f64, @floatFromInt(i + 1));
        }
        return .{ .data = try a.dupe(f64, &.{@round(combinations)}) };
    }
    // `Tuples` couples the selected components (like `couple` at their rank, e.g. `couple.vec`),
    // which generalizes to stacking any number of them.
    const stacks = isStacking(t);
    if (!scalar and k != 2 and !stacks) return error.WrongNumberOfArguments;
    const indices = try a.alloc(usize, k);
    var data: std.ArrayList(f64) = .empty;
    var count: usize = 0;
    var output_shape: ?[]const usize = if (!scalar and stacks) try std.mem.concat(a, usize, &.{ &.{k}, x.shape[1..] }) else null;
    try tupleSelections(memory, x, t, n, indices, 0, &data, &count, &output_shape);
    if (scalar) return .{ .data = try a.dupe(f64, &.{@floatFromInt(count)}) };
    if (output_shape == null) {
        var width: usize = 1;
        for (x.shape[1..]) |dim| width = try std.math.mul(usize, width, dim);
        const zeros = try a.alloc(f64, width);
        @memset(zeros, 0);
        const row: Value = .{ .data = zeros, .shape = x.shape[1..] };
        const mapped = try evaluateScope(memory, &.{t.function.*}, row, row);
        if (mapped.tuple != null) return error.ExpectedArray;
        output_shape = mapped.shape;
    }
    return .{ .data = try data.toOwnedSlice(a), .shape = try std.mem.concat(a, usize, &.{ &.{count}, output_shape.? }) };
}

fn isStacking(t: @FieldType(@import("../parser.zig").Instruction, "tuples")) bool {
    return t.function.* == .primitive and std.mem.eql(u8, t.function.primitive, "couple");
}

fn tupleSelections(memory: *ReservedBumpAllocator, x: Value, t: @FieldType(@import("../parser.zig").Instruction, "tuples"), n: usize, indices: []usize, depth: usize, data: *std.ArrayList(f64), count: *usize, output_shape: *?[]const usize) anyerror!void {
    const a = memory.allocator();
    if (depth == indices.len) {
        count.* = try std.math.add(usize, count.*, 1);
        if (x.shape.len != 0) {
            var width: usize = 1;
            for (x.shape[1..]) |dim| width = try std.math.mul(usize, width, dim);
            if (isStacking(t)) {
                for (indices) |index| try data.appendSlice(a, x.data[index * width ..][0..width]);
                return;
            }
            const checkpoint = memory.checkpoint();
            const first: Value = .{ .data = x.data[indices[0] * width ..][0..width], .shape = x.shape[1..] };
            const second: Value = .{ .data = x.data[indices[1] * width ..][0..width], .shape = x.shape[1..] };
            const mapped = try evaluateScope(memory, &.{t.function.*}, first, second);
            if (mapped.tuple != null) return error.ExpectedArray;
            if (output_shape.*) |shape| {
                if (!std.mem.eql(usize, shape, mapped.shape)) return shapeMismatch(@src().fn_name, &.{ firstResult(data.items, shape), mapped });
            }
            const saved = try @import("../memory.zig").ReturnImpl(memory, checkpoint, mapped);
            if (output_shape.* == null) output_shape.* = try a.dupe(usize, saved.shape);
            try data.appendSlice(a, saved.data);
        }
        return;
    }
    for (0..n) |i| {
        var reps: usize = 1;
        for (indices[0..depth]) |j| {
            const checkpoint = memory.checkpoint();
            const predicate = try evaluateScope(memory, &.{t.predicate.*}, .{ .data = &.{@floatFromInt(j)} }, .{ .data = &.{@floatFromInt(i)} });
            if (predicate.tuple != null or predicate.shape.len != 0 or predicate.data.len != 1) return error.InvalidInput;
            const times = try natural(predicate.data[0]);
            if (indices.len > 2 and times > 1) return error.InvalidInput;
            reps = times;
            memory.restore(checkpoint);
            if (reps == 0) break;
        }
        indices[depth] = i;
        for (0..reps) |_| try tupleSelections(memory, x, t, n, indices, depth + 1, data, count, output_shape);
    }
}

/// Exact structural equality, including tuple nesting and array shape.
fn sameValue(x: Value, y: Value) bool {
    if (x.tuple) |xs| {
        const ys = y.tuple orelse return false;
        if (xs.len != ys.len) return false;
        for (xs, ys) |left, right| if (!sameValue(left, right)) return false;
        return true;
    }
    return y.tuple == null and std.mem.eql(usize, x.shape, y.shape) and std.mem.eql(f64, x.data, y.data);
}

pub fn repeat(memory: *ReservedBumpAllocator, x: Value, y: Value, r: @FieldType(@import("../parser.zig").Instruction, "repeat")) anyerror!Value {
    // An infinite count repeats until the value stops changing.
    var count: usize = 0;
    const value = r.count orelse y;
    if (value.tuple != null or value.shape.len != 0 or value.data.len != 1) return error.InvalidInput;
    const n = value.data[0];
    const fixed = std.math.isPositiveInf(n);
    if (!fixed) {
        if (!std.math.isFinite(n) or n < 0 or @floor(n) != n or n >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) return error.InvalidInput;
        count = @intFromFloat(n);
    }
    const checkpoint = memory.checkpoint();
    var left = x;
    var right = y;
    var i: usize = 0;
    while (fixed or i < count) : (i += 1) {
        // A single dyad holds its right argument constant: `y` when the count is bound, else the original `x`.
        const constant = if (r.count != null) y else x;
        const next_left = try evaluateScope(memory, &.{r.first.*}, left, if (r.second != null) right else constant);
        const next_right = if (r.second) |f| try evaluateScope(memory, &.{f.*}, left, right) else next_left;
        const done = fixed and sameValue(left, next_left) and (r.second == null or sameValue(right, next_right));
        // Preserve both outputs together before reclaiming the previous iteration.
        const pair = try @import("../memory.zig").ReturnImpl(memory, checkpoint, .{ .tuple = &.{ next_left, next_right } });
        left = pair.tuple.?[0];
        right = pair.tuple.?[1];
        if (r.check) {
            const iteration = i + 1;
            if (iteration & (iteration - 1) == 0) try @import("../logging.zig").printIteration(iteration);
        }
        if (done) break;
    }
    if (r.second != null) return @import("../primitives.zig").lookup("couple").?(memory.allocator(), left, right);
    return left;
}

/// Stable leading-axis sort using a strict comes-before predicate on rows.
pub fn sortWith(memory: *ReservedBumpAllocator, x: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    if (x.tuple != null) return error.InvalidInput;
    if (x.shape.len == 0 or x.shape[0] < 2) return x;
    const a = memory.allocator();
    const count = x.shape[0];
    const indices = try a.alloc(usize, count);
    const scratch = try a.alloc(usize, count);
    for (indices, 0..) |*index, i| index.* = i;
    var run: usize = 1;
    while (run < count) : (run *= 2) {
        var start: usize = 0;
        while (start < count) : (start += 2 * run) {
            const middle = @min(start + run, count);
            const end = @min(start + 2 * run, count);
            var left = start;
            var right = middle;
            for (scratch[start..end]) |*target| {
                const take_right = left < middle and right < end and blk: {
                    const checkpoint = memory.checkpoint();
                    defer memory.restore(checkpoint);
                    const rhs = try rowArgument(a, x, indices[right]);
                    const lhs = try rowArgument(a, x, indices[left]);
                    const comparison = try evaluateScope(memory, &.{function.*}, rhs, lhs);
                    if (comparison.tuple != null or comparison.shape.len != 0 or comparison.data.len != 1) return error.InvalidInput;
                    if (comparison.data[0] != 0 and comparison.data[0] != 1) return error.InvalidInput;
                    break :blk comparison.data[0] == 1;
                };
                if (left == middle or take_right) {
                    target.* = indices[right];
                    right += 1;
                } else {
                    target.* = indices[left];
                    left += 1;
                }
            }
        }
        @memcpy(indices, scratch);
    }
    const width = x.data.len / count;
    const data = try a.alloc(f64, x.data.len);
    for (indices, 0..) |source, target| @memcpy(data[target * width ..][0..width], x.data[source * width ..][0..width]);
    return .{ .data = data, .shape = x.shape };
}

/// Return the first matching cell along the selected axis, without evaluating later cells.
pub fn find(memory: *ReservedBumpAllocator, x: Value, predicate: *const @import("../parser.zig").Instruction, dimensions: usize) anyerror!Value {
    if (x.tuple != null) return error.ExpectedArray;
    const input = if (x.shape.len == 0) Value{ .data = x.data, .shape = &.{1} } else x;
    if (dimensions >= input.shape.len) return error.InvalidComponent;
    const axis = input.shape.len - dimensions - 1;
    const cell_shape = input.shape[axis + 1 ..];
    var size: usize = 1;
    for (cell_shape) |dim| size *= dim;
    var count: usize = 1;
    for (input.shape[0..axis]) |dim| count *= dim;
    const a = memory.allocator();
    const shape = try a.alloc(usize, input.shape.len - 1);
    @memcpy(shape[0..axis], input.shape[0..axis]);
    @memcpy(shape[axis..], cell_shape);
    const data = try a.alloc(f64, count * size);
    for (0..count) |row| {
        for (0..input.shape[axis]) |column| {
            const cell: Value = .{ .data = input.data[(row * input.shape[axis] + column) * size ..][0..size], .shape = cell_shape };
            const checkpoint = memory.checkpoint();
            const matched = blk: {
                defer memory.restore(checkpoint);
                const result = try evaluateScope(memory, &.{predicate.*}, cell, .{});
                if (result.tuple != null or result.shape.len != 0 or result.data.len != 1) return error.ExpectedScalar;
                break :blk result.data[0] != 0;
            };
            if (matched) {
                @memcpy(data[row * size ..][0..size], cell.data);
                break;
            }
        } else return error.NoMatch;
    }
    return .{ .data = data, .shape = shape };
}

/// A memo key: any array of the root's rank. Data is compared bitwise, with
/// `-0` normalized to `0`, so every number (even `NaN`) is a usable key.
const RecurseKey = struct { shape: []const usize, data: []const f64 };

const RecurseEntry = struct {
    /// Set while the node is being computed, to detect dependency cycles.
    pending: bool = true,
    value: []const f64 = &.{},
};

const RecurseKeyContext = struct {
    pub fn hash(_: @This(), key: RecurseKey) u64 {
        var hasher = std.hash.Wyhash.init(0);
        hasher.update(std.mem.sliceAsBytes(key.shape));
        hasher.update(std.mem.sliceAsBytes(key.data));
        return hasher.final();
    }

    pub fn eql(_: @This(), lhs: RecurseKey, rhs: RecurseKey) bool {
        return std.mem.eql(usize, lhs.shape, rhs.shape) and
            std.mem.eql(u8, std.mem.sliceAsBytes(lhs.data), std.mem.sliceAsBytes(rhs.data));
    }
};

const RecurseMap = std.HashMapUnmanaged(RecurseKey, *RecurseEntry, RecurseKeyContext, std.hash_map.default_max_load_percentage);

const Recurse = struct {
    memory: *ReservedBumpAllocator,
    /// Owns the memo table. It is separate from `memory`, whose frames are
    /// restored as the recursion unwinds, so the table can grow at any depth.
    cache: std.mem.Allocator,
    functions: @FieldType(@import("../parser.zig").Instruction, "recurse"),
    rank: usize,
    /// The shape of every result, fixed by the first result computed.
    component: ?[]const usize = null,
    map: RecurseMap = .empty,

    fn check(self: *Recurse, result: Value) !void {
        if (result.tuple != null) return error.ExpectedArray;
        for (result.data) |number| if (std.math.isNan(number)) return error.RecurseSentinelResult;
        if (self.component) |component| {
            if (!std.mem.eql(usize, result.shape, component)) {
                std.debug.print("RecurseResultShapeMismatch: expected shape {any}, got {any}\n", .{ component, result.shape });
                return error.RecurseResultShapeMismatch;
            }
        } else self.component = try self.cache.dupe(usize, result.shape);
    }

    fn visit(self: *Recurse, node: Value) anyerror!Value {
        if (node.tuple != null or node.shape.len != self.rank) return error.InvalidRecurseIndex;
        const checkpoint = self.memory.checkpoint();
        const a = self.memory.allocator();
        const normalized = try a.alloc(f64, node.data.len);
        for (node.data, normalized) |number, *destination| destination.* = number + 0.0;
        const slot = try self.map.getOrPut(self.cache, .{ .shape = node.shape, .data = normalized });
        if (slot.found_existing) {
            const entry = slot.value_ptr.*;
            if (entry.pending) return error.RecurseCycle;
            self.memory.restore(checkpoint);
            return .{ .data = entry.value, .shape = self.component.? };
        }
        // The key must outlive this frame.
        slot.key_ptr.* = .{ .shape = try self.cache.dupe(usize, node.shape), .data = try self.cache.dupe(f64, normalized) };
        const entry = try self.cache.create(RecurseEntry);
        entry.* = .{};
        slot.value_ptr.* = entry;

        const base = try evaluateScope(self.memory, &.{self.functions.base.*}, node, node);
        var result = base;
        if (isRecurseSentinel(base)) {
            const children = try evaluateScope(self.memory, &.{self.functions.children.*}, node, node);
            // Children are a single key, the rows of an array of keys, or the
            // items of a tuple of keys, which may differ in shape.
            const single = children.tuple == null and children.shape.len == self.rank;
            if (children.tuple == null and !single and children.shape.len != self.rank + 1) return error.InvalidRecurseIndex;
            const count = if (children.tuple) |items| items.len else if (single) 1 else children.shape[0];
            var values: []f64 = &.{};
            for (0..count) |i| {
                const child = if (children.tuple) |items| items[i] else if (single) children else try rowArgument(a, children, i);
                const value = (try self.visit(child)).data;
                if (i == 0) values = try a.alloc(f64, try std.math.mul(usize, count, value.len));
                @memcpy(values[i * value.len ..][0..value.len], value);
            }
            const component = self.component orelse return error.RecurseUnknownShape;
            const resolved: Value = .{ .data = values, .shape = if (single) component else try std.mem.concat(a, usize, &.{ &.{count}, component }) };
            result = if (functionArity(self.functions.combine.*) == 2)
                try evaluateScope(self.memory, &.{self.functions.combine.*}, if (self.functions.child_indices) children else node, resolved)
            else
                try evaluateScope(self.memory, &.{self.functions.combine.*}, resolved, resolved);
        }
        try self.check(result);
        entry.value = try self.cache.dupe(f64, result.data);
        entry.pending = false;
        self.memory.restore(checkpoint);
        return .{ .data = entry.value, .shape = self.component.? };
    }
};

/// The base case declines with null (`NaN`) or an empty array.
fn isRecurseSentinel(value: Value) bool {
    if (value.tuple != null) return false;
    return value.data.len == 0 or (value.shape.len == 0 and value.data.len == 1 and std.math.isNan(value.data[0]));
}

pub fn recurse(memory: *ReservedBumpAllocator, initial: Value, functions: @FieldType(@import("../parser.zig").Instruction, "recurse")) anyerror!Value {
    if (initial.tuple != null) return error.InvalidRecurseIndex;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const checkpoint = memory.checkpoint();
    errdefer memory.restore(checkpoint);
    var state: Recurse = .{ .memory = memory, .cache = arena.allocator(), .functions = functions, .rank = initial.shape.len };
    const result = try state.visit(initial);
    // The result lives in the arena: copy it into the caller's frame.
    return @import("../memory.zig").ReturnImpl(memory, checkpoint, result);
}

/// `Paths [{neighbors goal}]`: Dijkstra from `x` to every node for which `goal` is truthy.
/// `neighbors` returns the neighboring nodes as the rows of an array (or a single node),
/// or a tuple `(nodes, costs)`; without costs every edge costs 1. Dyadic operands receive `y`.
/// Without costs, the result is every shortest path stacked, shape `{paths, length, ...node}`;
/// with costs, it is the tuple `(path1, …, pathN, cost)`, as paths may differ in length.
/// When no goal is reachable, it is the paths stacked with none, or with costs the tuple `(∞)`.
/// `Paths [{neighbors goal heuristic}]` is the same search guided by `heuristic` (A*), a lower bound on the cost to a goal.
/// `Path [{...}]` stops at the first goal reached and returns one shortest path, shape `{length, ...node}`,
/// or with costs the tuple `(path, cost)`; when no goal is reachable, an empty path (with costs, cost `∞`).
pub fn shortestPath(memory: *ReservedBumpAllocator, x: Value, y: Value, functions: @FieldType(@import("../parser.zig").Instruction, "shortest_path")) anyerror!Value {
    if (x.tuple != null) return error.ExpectedArray;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const cache = arena.allocator();
    const checkpoint = memory.checkpoint();
    errdefer memory.restore(checkpoint);
    const rank = x.shape.len;

    const Search = struct {
        cache: std.mem.Allocator,
        nodes: std.ArrayList(RecurseKey) = .empty,
        costs: std.ArrayList(f64) = .empty,
        parents: std.ArrayList(std.ArrayList(usize)) = .empty,
        indices: std.HashMapUnmanaged(RecurseKey, usize, RecurseKeyContext, std.hash_map.default_max_load_percentage) = .empty,

        fn intern(self: *@This(), node: Value) !usize {
            if (node.tuple != null) return error.InvalidShortestPathNode;
            const normalized = try self.cache.alloc(f64, node.data.len);
            for (node.data, normalized) |number, *destination| destination.* = number + 0.0;
            const key: RecurseKey = .{ .shape = try self.cache.dupe(usize, node.shape), .data = normalized };
            const slot = try self.indices.getOrPut(self.cache, key);
            if (!slot.found_existing) {
                slot.value_ptr.* = self.nodes.items.len;
                try self.nodes.append(self.cache, key);
                try self.costs.append(self.cache, std.math.inf(f64));
                try self.parents.append(self.cache, .empty);
            }
            return slot.value_ptr.*;
        }

        fn value(self: *@This(), index: usize) Value {
            const key = self.nodes.items[index];
            return .{ .data = key.data, .shape = key.shape };
        }
    };
    const Visit = struct {
        node: usize,
        cost: f64,
        /// `cost` plus the heuristic's estimate of the cost still to a goal.
        priority: f64,
        /// Lowest priority first; among equal priorities the costlier visit, which is nearer a goal.
        fn order(_: void, lhs: @This(), rhs: @This()) std.math.Order {
            const by_priority = std.math.order(lhs.priority, rhs.priority);
            return if (by_priority != .eq) by_priority else std.math.order(rhs.cost, lhs.cost);
        }
    };
    var search: Search = .{ .cache = cache };
    var queue: std.PriorityQueue(Visit, void, Visit.order) = .initContext({});
    const start = try search.intern(x);
    search.costs.items[start] = 0;
    const Estimate = struct {
        fn of(estimate_memory: *ReservedBumpAllocator, heuristic: ?*const @import("../parser.zig").Instruction, node: Value, second: Value) !f64 {
            const function = heuristic orelse return 0;
            const estimate_checkpoint = estimate_memory.checkpoint();
            defer estimate_memory.restore(estimate_checkpoint);
            const estimate = try evaluateScope(estimate_memory, &.{function.*}, node, if (functionArity(function.*) == 2) second else node);
            if (estimate.tuple != null or estimate.data.len != 1) {
                std.debug.print("Paths: the heuristic must return a scalar, got shape {any}\n", .{estimate.shape});
                return error.ShortestPathHeuristicNotScalar;
            }
            if (!(estimate.data[0] >= 0)) {
                std.debug.print("Paths: the heuristic must not be negative, got {d}\n", .{estimate.data[0]});
                return error.ShortestPathNegativeHeuristic;
            }
            return estimate.data[0];
        }
    };
    try queue.push(cache, .{ .node = start, .cost = 0, .priority = try Estimate.of(memory, functions.heuristic, x, y) });

    var has_costs: ?bool = null;
    var shortest = std.math.inf(f64);
    var ends: std.ArrayList(usize) = .empty;
    while (queue.pop()) |visit| {
        if (visit.cost > search.costs.items[visit.node]) continue;
        if (visit.priority > shortest) break;
        const iteration = memory.checkpoint();
        defer memory.restore(iteration);
        const node = search.value(visit.node);
        const reached = try evaluateScope(memory, &.{functions.goal.*}, node, if (functionArity(functions.goal.*) == 2) y else node);
        if (reached.tuple != null or reached.data.len != 1) {
            std.debug.print("Paths: the goal function must return a scalar, got shape {any}\n", .{reached.shape});
            return error.ShortestPathGoalNotScalar;
        }
        if (reached.data[0] != 0) {
            try ends.append(cache, visit.node);
            shortest = visit.cost;
            if (functions.first) break;
            continue;
        }
        const result = try evaluateScope(memory, &.{functions.neighbors.*}, node, if (functionArity(functions.neighbors.*) == 2) y else node);
        const with_costs = result.tuple != null;
        if (has_costs) |previous| {
            if (previous != with_costs) {
                std.debug.print("Paths: the neighbors function must always or never return costs\n", .{});
                return error.ShortestPathInconsistentCosts;
            }
        } else has_costs = with_costs;
        var neighbors = result;
        var edge_costs: Value = .{ .data = &.{1} };
        if (result.tuple) |items| {
            if (items.len != 2 or items[0].tuple != null or items[1].tuple != null) {
                std.debug.print("Paths: the neighbors function must return the nodes, or a tuple (nodes, costs)\n", .{});
                return error.InvalidShortestPathNode;
            }
            edge_costs = items[1];
            neighbors = items[0];
        }
        const single = neighbors.data.len > 0 and neighbors.shape.len == rank;
        if (neighbors.data.len > 0 and !single and neighbors.shape.len != rank + 1) {
            std.debug.print("Paths: neighbors of a rank {d} node must be an array of rank {d}, got shape {any}\n", .{ rank, rank + 1, neighbors.shape });
            return error.InvalidShortestPathNode;
        }
        const count: usize = if (neighbors.data.len == 0) 0 else if (single) 1 else neighbors.shape[0];
        if (edge_costs.data.len != 1 and edge_costs.data.len != count) {
            std.debug.print("Paths: {d} costs for {d} neighbors\n", .{ edge_costs.data.len, count });
            return error.ShortestPathCostCountMismatch;
        }
        for (0..count) |i| {
            const edge = edge_costs.data[if (edge_costs.data.len == 1) 0 else i];
            if (!(edge >= 0)) {
                std.debug.print("Paths: costs must not be negative, got {d}\n", .{edge});
                return error.ShortestPathNegativeCost;
            }
            const neighbor = try search.intern(if (single) neighbors else try rowArgument(cache, neighbors, i));
            const cost = visit.cost + edge;
            const known = search.costs.items[neighbor];
            if (cost > known) continue;
            const parents = &search.parents.items[neighbor];
            if (cost < known) {
                parents.clearRetainingCapacity();
                search.costs.items[neighbor] = cost;
                try queue.push(cache, .{ .node = neighbor, .cost = cost, .priority = cost + try Estimate.of(memory, functions.heuristic, search.value(neighbor), y) });
            }
            // `Path` keeps only the first parent: one path needs no ties.
            if (functions.first and parents.items.len > 0) continue;
            if (std.mem.indexOfScalar(usize, parents.items, visit.node) == null) try parents.append(cache, visit.node);
        }
    }

    // Walk back from each goal through every parent, depth first, smallest node index first.
    std.mem.sort(usize, ends.items, {}, std.sort.asc(usize));
    var paths: std.ArrayList(Value) = .empty;
    const Step = struct { node: usize, depth: usize };
    var stack: std.ArrayList(Step) = .empty;
    var trail: std.ArrayList(usize) = .empty;
    for (ends.items) |end| {
        try stack.append(cache, .{ .node = end, .depth = 0 });
        while (stack.pop()) |step| {
            trail.shrinkRetainingCapacity(step.depth);
            try trail.append(cache, step.node);
            const parents = search.parents.items[step.node].items;
            if (parents.len == 0) {
                const node_shape = search.nodes.items[trail.items[0]].shape;
                var data: std.ArrayList(f64) = .empty;
                var i = trail.items.len;
                while (i > 0) {
                    i -= 1;
                    const key = search.nodes.items[trail.items[i]];
                    if (!std.mem.eql(usize, key.shape, node_shape)) {
                        std.debug.print("Paths: cannot make a path from nodes of shapes {any} and {any}\n", .{ node_shape, key.shape });
                        return error.ShortestPathNodeShapeMismatch;
                    }
                    try data.appendSlice(cache, key.data);
                }
                try paths.append(cache, .{ .data = data.items, .shape = try std.mem.concat(cache, usize, &.{ &.{trail.items.len}, node_shape }) });
                continue;
            }
            std.mem.sort(usize, parents, {}, std.sort.asc(usize));
            var j = parents.len;
            while (j > 0) {
                j -= 1;
                try stack.append(cache, .{ .node = parents[j], .depth = step.depth + 1 });
            }
        }
    }

    const result: Value = if (functions.first) blk: {
        const path: Value = if (paths.items.len > 0) paths.items[0] else .{ .data = &.{}, .shape = try std.mem.concat(cache, usize, &.{ &.{0}, x.shape }) };
        if (!(has_costs orelse false)) break :blk path;
        const items = try cache.alloc(Value, 2);
        items[0] = path;
        items[1] = .{ .data = try cache.dupe(f64, &.{shortest}) };
        break :blk .{ .tuple = items };
    } else if (has_costs orelse false) blk: {
        const items = try cache.alloc(Value, paths.items.len + 1);
        @memcpy(items[0..paths.items.len], paths.items);
        items[paths.items.len] = .{ .data = try cache.dupe(f64, &.{shortest}) };
        break :blk .{ .tuple = items };
    } else blk: {
        if (paths.items.len == 0) break :blk .{ .data = &.{}, .shape = try std.mem.concat(cache, usize, &.{ &.{ 0, 0 }, x.shape }) };
        var data: std.ArrayList(f64) = .empty;
        for (paths.items) |path| {
            if (!std.mem.eql(usize, path.shape, paths.items[0].shape)) return error.ShortestPathNodeShapeMismatch;
            try data.appendSlice(cache, path.data);
        }
        break :blk .{ .data = data.items, .shape = try std.mem.concat(cache, usize, &.{ &.{paths.items.len}, paths.items[0].shape }) };
    };
    // The result lives in the arena: copy it into the caller's frame.
    return @import("../memory.zig").ReturnImpl(memory, checkpoint, result);
}

/// The cells of `x` that `pick` would select with `indices`, where a `:` index selects the whole axis.
/// A rank-2 `indices` holds one `start end` row per axis of `x` (exactly as many rows as `x` has axes)
/// and keeps every axis, cut to `start` (inclusive) through `end` (exclusive): `[1_3 0_2]` is rows 1 and 2,
/// columns 0 and 1. A negative bound counts from the end, and `:` is the open bound: `[1_: :_2]`.
pub const Selection = struct {
    /// Storage offsets of each selected cell, in row-major order of the sliced axes.
    offsets: []const usize,
    /// Each cell holds `width` contiguous numbers.
    width: usize,
    shape: []const usize,

    /// The positions an index selects along one axis.
    const Range = struct { start: usize, len: usize, kept: bool };

    pub fn init(a: std.mem.Allocator, x: Value, indices: Value) !Selection {
        if (x.tuple != null or indices.tuple != null) return error.ExpectedArray;
        if (indices.shape.len > 2) return error.InvalidInput;
        const ranged = indices.shape.len == 2;
        if (ranged and (indices.shape[0] != x.shape.len or indices.shape[1] != 2)) return error.InvalidInput;
        const depth = if (ranged) indices.shape[0] else indices.data.len;
        if (depth > x.shape.len) return error.InvalidInput;
        const ranges = try a.alloc(Range, depth);
        defer a.free(ranges);
        for (ranges, x.shape[0..depth], 0..) |*range, dim, k| {
            if (ranged) {
                const start = try rangeBound(indices.data[2 * k], dim, 0);
                const end = try rangeBound(indices.data[2 * k + 1], dim, dim);
                if (end < start) return error.InvalidInput;
                range.* = .{ .start = start, .len = end - start, .kept = true };
            } else if (runtime.isSlice(indices.data[k])) {
                range.* = .{ .start = 0, .len = dim, .kept = true };
            } else {
                range.* = .{ .start = try selectionIndex(indices.data[k], dim), .len = 1, .kept = false };
            }
        }
        // Each axis contributes its start to a base offset; kept axes are iterated.
        var width: usize = 1;
        for (x.shape[depth..]) |dim| width = try std.math.mul(usize, width, dim);
        var base: usize = 0;
        var stride = width;
        const strides = try a.alloc(usize, depth);
        defer a.free(strides);
        var kept: std.ArrayList(usize) = .empty;
        defer kept.deinit(a);
        var k = depth;
        while (k > 0) {
            k -= 1;
            strides[k] = stride;
            base += try std.math.mul(usize, ranges[k].start, stride);
            if (ranges[k].kept) try kept.append(a, k);
            stride = try std.math.mul(usize, stride, x.shape[k]);
        }
        std.mem.reverse(usize, kept.items);
        const shape = try a.alloc(usize, kept.items.len + x.shape.len - depth);
        for (kept.items, 0..) |axis, i| shape[i] = ranges[axis].len;
        @memcpy(shape[kept.items.len..], x.shape[depth..]);
        var count: usize = 1;
        for (shape[0..kept.items.len]) |dim| count *= dim;
        const offsets = try a.alloc(usize, count);
        const counter = try a.alloc(usize, kept.items.len);
        defer a.free(counter);
        @memset(counter, 0);
        for (offsets) |*offset| {
            offset.* = base;
            for (kept.items, counter) |axis, index| offset.* += index * strides[axis];
            var i = counter.len;
            while (i > 0) {
                i -= 1;
                counter[i] += 1;
                if (counter[i] < ranges[kept.items[i]].len) break;
                counter[i] = 0;
            }
        }
        return .{ .offsets = offsets, .width = width, .shape = shape };
    }

    /// Copy the selected cells of `x` out into their own array.
    pub fn get(self: Selection, a: std.mem.Allocator, x: Value) !Value {
        const width = self.width;
        const selected = try a.alloc(f64, self.offsets.len * width);
        for (self.offsets, 0..) |offset, cell| @memcpy(selected[cell * width ..][0..width], x.data[offset..][0..width]);
        return .{ .data = selected, .shape = self.shape };
    }
};

/// Apply `function` to the part of `x` that `pick` would select with `indices`,
/// and put the result back in its place. A `:` index selects the whole axis.
pub fn focus(memory: *ReservedBumpAllocator, x: Value, indices: Value, function: *const @import("../parser.zig").Instruction) anyerror!Value {
    const a = memory.allocator();
    const selection = try Selection.init(a, x, indices);
    const focused = try selection.get(a, x);
    const updated = try evaluateScope(memory, &.{function.*}, focused, .{});
    if (updated.tuple != null or !std.mem.eql(usize, updated.shape, selection.shape)) return shapeMismatch(@src().fn_name, &.{ focused, updated });
    const width = selection.width;
    const data = try a.dupe(f64, x.data);
    for (selection.offsets, 0..) |offset, cell| @memcpy(data[offset..][0..width], updated.data[cell * width ..][0..width]);
    return .{ .data = data, .shape = x.shape };
}

/// A range bound in `0..=size`; a negative bound counts from the end, and `:` is `open`.
fn rangeBound(bound: f64, size: usize, open: usize) !usize {
    if (runtime.isSlice(bound)) return open;
    if (!std.math.isFinite(bound) or @trunc(bound) != bound) return error.InvalidInput;
    const limit: f64 = @floatFromInt(size);
    if (bound > limit or bound < -limit) return error.IndexOutOfBounds;
    const magnitude: usize = @intFromFloat(@abs(bound));
    return if (bound < 0) size - magnitude else magnitude;
}

fn selectionIndex(index: f64, size: usize) !usize {
    if (!std.math.isFinite(index) or @trunc(index) != index) return error.InvalidInput;
    const limit: f64 = @floatFromInt(size);
    if (index >= limit or index < -limit) return error.IndexOutOfBounds;
    const magnitude: usize = @intFromFloat(@abs(index));
    return if (index < 0) size - magnitude else magnitude;
}
