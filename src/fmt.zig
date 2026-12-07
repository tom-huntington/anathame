const std = @import("std");
const Lexer = @import("lexer.zig").Lexer;

/// ASCII combinator names and their Unicode spellings (see README).
pub const unicode_names = [_]struct { ascii: []const u8, unicode: []const u8 }{
    .{ .ascii = "sig", .unicode = "σ" },
    .{ .ascii = "delta", .unicode = "δ" },
    .{ .ascii = "psi", .unicode = "ψ" },
    .{ .ascii = "phi", .unicode = "φ" },
    .{ .ascii = "d2", .unicode = "𝒹₂" },
    .{ .ascii = "nu", .unicode = "ν" },
    .{ .ascii = "chi", .unicode = "χ" },
    .{ .ascii = "phi1", .unicode = "φ₁" },
    // The single-letter combinators are spelt with Mathematical Script letters.
    .{ .ascii = "b", .unicode = "𝒷" },
    .{ .ascii = "s", .unicode = "𝓈" },
    .{ .ascii = "d", .unicode = "𝒹" },
    .{ .ascii = "n", .unicode = "𝓃" },
    .{ .ascii = "x", .unicode = "𝓍" },
    .{ .ascii = "w", .unicode = "𝓌" },
    .{ .ascii = "c", .unicode = "𝒸" },
};

/// Lambda keywords and placeholders and their Unicode spellings.
pub const lambda_names = [_]struct { ascii: []const u8, unicode: []const u8 }{
    .{ .ascii = "lambda", .unicode = "λ" },
    .{ .ascii = "Lambda", .unicode = "Λ" },
    .{ .ascii = "_x", .unicode = "𝕩" },
    .{ .ascii = "_y", .unicode = "𝕪" },
    .{ .ascii = "_z", .unicode = "𝕫" },
    .{ .ascii = "_f", .unicode = "𝕗" },
    .{ .ascii = "_g", .unicode = "𝕘" },
};

const parser = @import("parser.zig");
const std_header = "# std imports\n";

/// Returns the `name = body` line for the std definition `token` refers to, if any.
fn stdLine(a: std.mem.Allocator, token: []const u8) !?[]const u8 {
    // A dotted call like `combinations.vec` uses the definition before the dot.
    const dot = std.mem.indexOfScalar(u8, token, '.') orelse token.len;
    const name = if (parser.stdlib.has(token)) token else token[0..dot];
    const body = parser.stdlib.get(name) orelse return null;
    return try std.fmt.allocPrint(a, "{s} = {s}", .{ name, try formatCode(a, body) });
}

/// Returns the ASCII spelling of a lambda keyword or placeholder, or `token` unchanged.
pub fn lambdaName(token: []const u8) []const u8 {
    for (lambda_names) |entry| if (std.mem.eql(u8, token, entry.unicode)) return entry.ascii;
    return token;
}

pub fn unicodeLambdaName(ascii: []const u8) ?[]const u8 {
    for (lambda_names) |entry| if (std.mem.eql(u8, ascii, entry.ascii)) return entry.unicode;
    return null;
}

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
/// Unicode spellings, `lambda`, `Lambda` and the placeholders `_x` `_y` `_z` `_f` `_g`
/// to `λ`, `Λ`, `𝕩` `𝕪` `𝕫` `𝕗` `𝕘`, `inf` to `∞`, the fanout `[{ ... }]` to `⟦ ... ⟧`, and the alternative operators `**` to `∗` and `***` to `⋆`.
/// Everything else, including strings, is left untouched. std definitions the
/// code uses are listed in an `# std imports` comment at the end of the file.
pub fn format(a: std.mem.Allocator, source: []const u8) ![]u8 {
    const newline = if (std.mem.indexOf(u8, source, "\r\n") != null) "\r\n" else "\n";
    // Drop the std imports comment from a previous format; it is rebuilt below.
    const header = try std.mem.concat(a, u8, &.{ newline, newline, std_header[0 .. std_header.len - 1], newline });
    const had_imports = std.mem.lastIndexOf(u8, source, header);
    const code = if (had_imports) |end| source[0..end] else source;

    var used: std.ArrayList([]const u8) = .empty;
    var lexer: Lexer = .{ .source = code };
    while (try lexer.next()) |token| {
        const line = (try stdLine(a, token)) orelse continue;
        for (used.items) |previous| {
            if (std.mem.eql(u8, previous, line)) break;
        } else try used.append(a, line);
    }

    const formatted = try formatCode(a, code);
    if (used.items.len == 0 and had_imports == null) return formatted;
    var out: std.ArrayList(u8) = .fromOwnedSlice(formatted);
    out.shrinkRetainingCapacity(std.mem.trimEnd(u8, out.items, " \t\r\n").len);
    if (used.items.len > 0) {
        try out.appendSlice(a, header);
        for (used.items) |line| try out.print(a, "# {s}{s}", .{ line, newline });
    } else try out.appendSlice(a, newline);
    return out.toOwnedSlice(a);
}

fn isMonadic(name: []const u8) bool {
    const ascii = asciiName(name);
    return std.mem.eql(u8, ascii, "w") or std.mem.eql(u8, ascii, "c");
}

/// Returns the lambda keyword ending a token like `wlambda` or `𝓌λ`, or "".
fn monadicLambdaSuffix(token: []const u8) []const u8 {
    for ([_][]const u8{ "lambda", "λ" }) |keyword| {
        if (std.mem.endsWith(u8, token, keyword) and isMonadic(token[0 .. token.len - keyword.len])) return keyword;
    }
    return "";
}

fn formatCode(a: std.mem.Allocator, source: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var lexer: Lexer = .{ .source = source };
    var copied: usize = 0;
    // Bracket depth, and the depths at which open `[{` fanouts close, to rewrite `[{ ... }]` as `⟦ ... ⟧`.
    var depth: usize = 0;
    var fanouts: std.ArrayList(usize) = .empty;
    while (try lexer.next()) |token| {
        const start = @intFromPtr(token.ptr) - @intFromPtr(source.ptr);
        if (std.mem.eql(u8, token, "[") and std.mem.startsWith(u8, source[lexer.offset..], "{")) {
            lexer.offset += 1;
            try out.appendSlice(a, source[copied..start]);
            try out.appendSlice(a, "⟦");
            copied = lexer.offset;
            depth += 1;
            try fanouts.append(a, depth);
            continue;
        }
        if (std.mem.eql(u8, token, "}") and fanouts.items.len > 0 and fanouts.items[fanouts.items.len - 1] == depth) {
            var look = lexer;
            if (try look.next()) |close| if (std.mem.eql(u8, close, "]")) {
                _ = fanouts.pop();
                depth -= 1;
                try out.appendSlice(a, source[copied..start]);
                try out.appendSlice(a, "⟧");
                lexer = look;
                copied = lexer.offset;
                continue;
            };
        }
        if (std.mem.eql(u8, token, "(") or std.mem.eql(u8, token, "{") or std.mem.eql(u8, token, "[") or std.mem.eql(u8, token, "⟦")) depth += 1;
        if ((std.mem.eql(u8, token, ")") or std.mem.eql(u8, token, "}") or std.mem.eql(u8, token, "]") or std.mem.eql(u8, token, "⟧")) and depth > 0) depth -= 1;
        var glyph: ?[]const u8 = if (std.mem.eql(u8, token, "**")) "∗" else if (std.mem.eql(u8, token, "***")) "⋆" else if (std.mem.eql(u8, token, "inf")) "∞" else if (std.mem.eql(u8, token, "-inf")) "-∞" else null;
        for (lambda_names) |entry| if (std.mem.eql(u8, token, entry.ascii)) {
            glyph = entry.unicode;
        };
        if (glyph) |replacement| {
            try out.appendSlice(a, source[copied..start]);
            try out.appendSlice(a, replacement);
            copied = start + token.len;
            continue;
        }
        const is_infix = token.len > 1 and token[0] == '|';
        // The monadic combinators also lex together with a following lambda keyword: `wlambda\`.
        const lambda_suffix = monadicLambdaSuffix(token);
        const name = if (is_infix) token[1..] else token[0 .. token.len - lambda_suffix.len];
        const rest = source[lexer.offset..];
        const is_prefix = !is_infix and (lambda_suffix.len > 0 or std.mem.startsWith(u8, rest, "(") or std.mem.startsWith(u8, rest, "{") or
            (isMonadic(name) and std.mem.startsWith(u8, rest, "\\\\")));
        if (!is_infix and !is_prefix) continue;
        const replacement = unicodeName(name) orelse continue;
        const name_start = start + token.len - lambda_suffix.len - name.len;
        try out.appendSlice(a, source[copied..name_start]);
        try out.appendSlice(a, replacement);
        if (lambda_suffix.len > 0) try out.appendSlice(a, "λ");
        copied = start + token.len;
    }
    try out.appendSlice(a, source[copied..]);
    return out.toOwnedSlice(a);
}

test format {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a |σ b |φ₁ c d |𝒹₂ e", try format(a, "a |sig b |phi1 c d |d2 e"));
    try std.testing.expectEqualStrings("\\ φ(take,2 drop,2 mul)", try format(a, "\\ phi(take,2 drop,2 mul)"));
    try std.testing.expectEqualStrings("χ{ sub not couple } |𝒷 |𝓃", try format(a, "chi{ sub not couple } |b |n"));
    try std.testing.expectEqualStrings("𝓌\\\\ couple 𝒸{sub} 𝓌λ\\ add,𝕩 \\ x", try format(a, "w\\\\ couple c{sub} wlambda\\ add,_x \\ x"));
    try std.testing.expectEqualStrings("\"|sig\" phi ~> |ν", try format(a, "\"|sig\" phi ~> |nu"));
    try std.testing.expectEqualStrings("a |σ b", try format(a, "a |σ b"));
}
