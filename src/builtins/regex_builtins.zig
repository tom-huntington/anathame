const std = @import("std");
const Value = @import("../runtime.zig").Value;
const regex = @import("regex");

// Strings contain Unicode codepoints as f64 values; zig-regex takes UTF-8.
fn stringBytes(a: std.mem.Allocator, value: Value) ![]u8 {
    if (value.tuple != null or value.shape.len != 1) return error.ExpectedString;
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(a);
    for (value.data) |number| {
        if (!std.math.isFinite(number) or number < 0 or number > 0x10ffff or @trunc(number) != number) return error.InvalidCharacter;
        var encoded: [4]u8 = undefined;
        const length = try std.unicode.utf8Encode(@intFromFloat(number), &encoded);
        try bytes.appendSlice(a, encoded[0..length]);
    }
    return bytes.toOwnedSlice(a);
}

/// 1 where the pattern matches each row string, else 0.
pub fn ismatch(a: std.mem.Allocator, input: Value, pattern: Value) !Value {
    const pattern_bytes = try stringBytes(a, pattern);
    defer a.free(pattern_bytes);
    var compiled = try regex.Regex.compile(a, pattern_bytes);
    defer compiled.deinit();
    if (input.tuple != null or input.shape.len == 0) return error.ExpectedString;
    const width = input.shape[input.shape.len - 1];
    var count_: usize = 1;
    for (input.shape[0 .. input.shape.len - 1]) |dim| count_ = try std.math.mul(usize, count_, dim);
    const data = try a.alloc(f64, count_);
    for (data, 0..) |*result, i| {
        const input_bytes = try stringBytes(a, .{ .data = input.data[i * width ..][0..width], .shape = &.{width} });
        defer a.free(input_bytes);
        result.* = @floatFromInt(@intFromBool(try compiled.isMatch(input_bytes)));
    }
    return .{ .data = data, .shape = try a.dupe(usize, input.shape[0 .. input.shape.len - 1]) };
}

/// Find non-overlapping numeric matches, or numeric capture groups when present.
pub fn all(a: std.mem.Allocator, input: Value, pattern: Value) !Value {
    const pattern_bytes = try stringBytes(a, pattern);
    defer a.free(pattern_bytes);
    const input_bytes = try stringBytes(a, input);
    defer a.free(input_bytes);
    var compiled = try regex.Regex.compile(a, pattern_bytes);
    defer compiled.deinit();
    const matches = try compiled.findAll(a, input_bytes);
    defer {
        for (matches) |*match| match.deinit(a);
        a.free(matches);
    }

    const columns = @max(compiled.capture_count, 1);
    const data = try a.alloc(f64, try std.math.mul(usize, matches.len, columns));
    errdefer a.free(data);
    for (matches, 0..) |match, row| {
        if (compiled.capture_count == 0) {
            data[row] = std.fmt.parseFloat(f64, match.slice) catch return error.InvalidInput;
        } else {
            for (match.captures, 0..) |capture, column| {
                data[row * columns + column] = std.fmt.parseFloat(f64, capture) catch return error.InvalidInput;
            }
        }
    }
    const shape = if (columns == 1)
        try a.dupe(usize, &.{matches.len})
    else
        try a.dupe(usize, &.{ matches.len, columns });
    return .{ .data = data, .shape = shape };
}

fn codepoints(a: std.mem.Allocator, bytes: []const u8) !Value {
    var data: std.ArrayList(f64) = .empty;
    errdefer data.deinit(a);
    var iterator = (try std.unicode.Utf8View.init(bytes)).iterator();
    while (iterator.nextCodepoint()) |cp| try data.append(a, @floatFromInt(cp));
    // Take the length before toOwnedSlice empties the list.
    const shape = try a.dupe(usize, &.{data.items.len});
    return .{ .data = try data.toOwnedSlice(a), .shape = shape };
}

/// The first match as a string, its capture group when there is one, or a tuple of its capture groups.
pub fn first(a: std.mem.Allocator, input: Value, pattern: Value) !Value {
    const pattern_bytes = try stringBytes(a, pattern);
    defer a.free(pattern_bytes);
    const input_bytes = try stringBytes(a, input);
    defer a.free(input_bytes);
    var compiled = try regex.Regex.compile(a, pattern_bytes);
    defer compiled.deinit();
    var match = (try compiled.find(input_bytes)) orelse {
        std.debug.print("RegexNoMatch: \"{s}\" does not match \"{s}\"\n", .{ input_bytes, pattern_bytes });
        return error.RegexNoMatch;
    };
    defer match.deinit(a);
    if (match.captures.len == 0) return codepoints(a, match.slice);
    if (match.captures.len == 1) return codepoints(a, match.captures[0]);
    const captures = try a.alloc(Value, match.captures.len);
    for (captures, match.captures) |*capture, bytes| capture.* = try codepoints(a, bytes);
    return .{ .tuple = captures };
}
