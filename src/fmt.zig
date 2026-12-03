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

/// Lambda keywords and placeholders and their Unicode spellings.
pub const lambda_names = [_]struct { ascii: []const u8, unicode: []const u8 }{
    .{ .ascii = "lambda", .unicode = "λ" },
    .{ .ascii = "Lambda", .unicode = "Λ" },
    .{ .ascii = "_x", .unicode = "𝕩" },
    .{ .ascii = "_y", .unicode = "𝕪" },
    .{ .ascii = "_f", .unicode = "𝕗" },
    .{ .ascii = "_g", .unicode = "𝕘" },
    .{ .ascii = "_c", .unicode = "𝕔" },
};

const Alias = struct { name: []const u8, body: []const u8 };

/// Built-in definitions, written with the same syntax as user definitions. A
/// `.comp` in the body takes the suffix of the call (`combinations.vec`), or none.
pub const defined_aliases = [_]Alias{
    .{ .name = "Filter", .body = "Lambda\\ _f |sig keep.comp" },
    .{ .name = "Pairwise", .body = "Lambda\\ Stencil,2 _f" },
    .{ .name = "Sort.by", .body = "Lambda\\ _f rise |sig select" },
    .{ .name = "combinations", .body = "\\ Tuples.comp,2 less" },
};

/// Built-in function aliases: the parser replaces each name with its body.
const function_aliases = [_]Alias{
    .{ .name = "all", .body = "Fold,1 and" },
    .{ .name = "any", .body = "Fold,0 or" },
    .{ .name = "sum", .body = "Fold,0 add" },
    .{ .name = "total", .body = "(flatten sum)" },
    .{ .name = "product", .body = "Reduce mul" },
    .{ .name = "lines", .body = "split,@\\n" },
    .{ .name = "inc", .body = "add,1" },
    .{ .name = "dec", .body = "sub,1" },
    .{ .name = "differences", .body = "(Stencil,2 Flip sub)" },
    .{ .name = "counts", .body = "(sort unkeep)" },
    .{ .name = "rsub", .body = "{Flip sub}" },
};

/// `dot_product` is built into the parser as `InnerProduct add mul`, so that it
/// can also take a constant: `dot_product,v`.
const special_aliases = [_]Alias{
    .{ .name = "dot_product", .body = "InnerProduct add mul" },
};

/// Returns the body the function alias `token` expands to, if it is one.
pub fn functionAlias(token: []const u8) ?[]const u8 {
    for (function_aliases) |alias| if (std.mem.eql(u8, token, alias.name)) return alias.body;
    return null;
}

const aliases_header = "# Aliases used\n";

/// Returns the `name = body` line for the alias `token` refers to, if any.
fn aliasLine(a: std.mem.Allocator, token: []const u8) !?[]const u8 {
    // A dotted call like `combinations.vec` uses the definition before the dot.
    const dot = std.mem.indexOfScalar(u8, token, '.') orelse token.len;
    const alias: Alias = for (defined_aliases ++ function_aliases ++ special_aliases) |alias| {
        if (std.mem.eql(u8, token, alias.name)) break alias;
    } else for (defined_aliases) |alias| {
        if (std.mem.eql(u8, token[0..dot], alias.name)) break alias;
    } else return null;
    return try std.fmt.allocPrint(a, "{s} = {s}", .{ alias.name, try formatCode(a, alias.body) });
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
/// Unicode spellings, `lambda`, `Lambda` and the placeholders `_x` `_y` `_f` `_g` `_c`
/// to `λ`, `Λ`, `𝕩` `𝕪` `𝕗` `𝕘` `𝕔`, and the alternative operators `**` to `∗` and `***` to `⋆`.
/// Everything else, including strings, is left untouched. Built-in aliases the
/// code uses are listed in an `# Aliases used` comment at the end of the file.
pub fn format(a: std.mem.Allocator, source: []const u8) ![]u8 {
    const newline = if (std.mem.indexOf(u8, source, "\r\n") != null) "\r\n" else "\n";
    // Drop the alias comment from a previous format; it is rebuilt below.
    const header = try std.mem.concat(a, u8, &.{ newline, newline, aliases_header[0 .. aliases_header.len - 1], newline });
    const had_aliases = std.mem.lastIndexOf(u8, source, header);
    const code = if (had_aliases) |end| source[0..end] else source;

    var used: std.ArrayList([]const u8) = .empty;
    var lexer: Lexer = .{ .source = code };
    while (try lexer.next()) |token| {
        const line = (try aliasLine(a, token)) orelse continue;
        for (used.items) |previous| {
            if (std.mem.eql(u8, previous, line)) break;
        } else try used.append(a, line);
    }

    const formatted = try formatCode(a, code);
    if (used.items.len == 0 and had_aliases == null) return formatted;
    var out: std.ArrayList(u8) = .fromOwnedSlice(formatted);
    out.shrinkRetainingCapacity(std.mem.trimEnd(u8, out.items, " \t\r\n").len);
    if (used.items.len > 0) {
        try out.appendSlice(a, header);
        for (used.items) |line| try out.print(a, "# {s}{s}", .{ line, newline });
    } else try out.appendSlice(a, newline);
    return out.toOwnedSlice(a);
}

fn formatCode(a: std.mem.Allocator, source: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var lexer: Lexer = .{ .source = source };
    var copied: usize = 0;
    while (try lexer.next()) |token| {
        const start = @intFromPtr(token.ptr) - @intFromPtr(source.ptr);
        var glyph: ?[]const u8 = if (std.mem.eql(u8, token, "**")) "∗" else if (std.mem.eql(u8, token, "***")) "⋆" else null;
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
