const std = @import("std");
const Lexer = @import("lexer.zig").Lexer;

/// ASCII combinator names and their Unicode spellings (see README).
pub const unicode_names = [_]struct { ascii: []const u8, unicode: []const u8 }{
    .{ .ascii = "sig", .unicode = "σ" },
    .{ .ascii = "delta", .unicode = "δ" },
    .{ .ascii = "psi", .unicode = "ψ" },
    .{ .ascii = "phi", .unicode = "φ" },
    .{ .ascii = "d2", .unicode = "d₂" },
    .{ .ascii = "nu", .unicode = "ν" },
    .{ .ascii = "chi", .unicode = "χ" },
    .{ .ascii = "phi1", .unicode = "φ₁" },
};

/// Returns the ASCII name for a Unicode combinator spelling, or `name` unchanged.
pub fn asciiName(name: []const u8) []const u8 {
    for (unicode_names) |entry| if (std.mem.eql(u8, name, entry.unicode)) return entry.ascii;
    return name;
}

fn unicodeName(name: []const u8) ?[]const u8 {
    for (unicode_names) |entry| if (std.mem.eql(u8, name, entry.ascii)) return entry.unicode;
    return null;
}

/// Rewrites ASCII combinator names (`|sig`, and prefix `sig(`/`sig{`) to their
/// Unicode spellings, and the alternative operators `**` to `⁎` and `***` to `⁕`.
/// Everything else, including strings, is left untouched.
pub fn format(a: std.mem.Allocator, source: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var lexer: Lexer = .{ .source = source };
    var copied: usize = 0;
    while (try lexer.next()) |token| {
        const start = @intFromPtr(token.ptr) - @intFromPtr(source.ptr);
        const glyph: ?[]const u8 = if (std.mem.eql(u8, token, "**")) "⁎" else if (std.mem.eql(u8, token, "***")) "⁕" else null;
        if (glyph) |replacement| {
            try out.appendSlice(a, source[copied..start]);
            try out.appendSlice(a, replacement);
            copied = start + token.len;
            continue;
        }
        const is_infix = token.len > 1 and token[0] == '|';
        const name = if (is_infix) token[1..] else token;
        const is_prefix = !is_infix and lexer.offset < source.len and (source[lexer.offset] == '(' or source[lexer.offset] == '{');
        if (!is_infix and !is_prefix) continue;
        const replacement = unicodeName(name) orelse continue;
        const name_start = start + token.len - name.len;
        try out.appendSlice(a, source[copied..name_start]);
        try out.appendSlice(a, replacement);
        copied = start + token.len;
    }
    try out.appendSlice(a, source[copied..]);
    return out.toOwnedSlice(a);
}

test format {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a |σ b |φ₁ c d |d₂ e", try format(a, "a |sig b |phi1 c d |d2 e"));
    try std.testing.expectEqualStrings("\\ φ(take,2 drop,2 mul)", try format(a, "\\ phi(take,2 drop,2 mul)"));
    try std.testing.expectEqualStrings("χ{ sub not couple } |b |n", try format(a, "chi{ sub not couple } |b |n"));
    try std.testing.expectEqualStrings("\"|sig\" phi ~> |ν", try format(a, "\"|sig\" phi ~> |nu"));
    try std.testing.expectEqualStrings("a |σ b", try format(a, "a |σ b"));
}
