const std = @import("std");
pub const Lexer = struct {
    source: []const u8,
    offset: usize = 0,
    function_name: ?[]const u8 = null,
    /// Set by `argumentList` for the `sequence` that parses its items: there, an item may itself be a `[{...}]` list.
    argument_list: bool = false,
    pub fn next(self: *Lexer) !?[]const u8 {
        while (self.offset < self.source.len) {
            const b = self.source[self.offset];
            if (b == '#') {
                // Comments run from `#` to the end of the line.
                while (self.offset < self.source.len and self.source[self.offset] != '\n') self.offset += 1;
            } else if (std.ascii.isWhitespace(b) or b == ';') {
                self.offset += 1;
            } else break;
        }
        if (self.offset == self.source.len) return null;
        for ([_][]const u8{ "less than", "greater than" }) |name| {
            if (!std.mem.startsWith(u8, self.source[self.offset..], name)) continue;
            const end = self.offset + name.len;
            if (end == self.source.len or (!std.ascii.isAlphanumeric(self.source[end]) and self.source[end] != '_')) {
                const phrase = self.source[self.offset..end];
                self.offset = end;
                return phrase;
            }
        }
        const start = self.offset;
        for ([_][]const u8{ "∗", "⋆", "⟦", "⟧" }) |glyph| {
            if (std.mem.startsWith(u8, self.source[start..], glyph)) {
                self.offset = start + glyph.len;
                return self.source[start..self.offset];
            }
        }
        const c = self.source[self.offset];
        self.offset += 1;
        if (c == '$') {
            if (self.offset == self.source.len or self.source[self.offset] != ' ') {
                @import("parser.zig").reportAt(self.source[start..self.offset], "InvalidInput: a `$` string line must be followed by a space: write `$ ` (even for an empty line), and continue a string with `$ ` on the next line.\n", .{});
                return error.InvalidInput;
            }
            self.offset += 1;
            while (true) {
                while (self.offset < self.source.len and self.source[self.offset] != '\n' and self.source[self.offset] != '\r') self.offset += 1;
                const end = self.offset;
                var next_line = end;
                if (next_line < self.source.len and self.source[next_line] == '\r') next_line += 1;
                if (next_line == self.source.len or self.source[next_line] != '\n') return self.source[start..end];
                next_line += 1;
                while (next_line < self.source.len and (self.source[next_line] == ' ' or self.source[next_line] == '\t')) next_line += 1;
                if (!std.mem.startsWith(u8, self.source[next_line..], "$ ")) return self.source[start..end];
                self.offset = next_line + 2;
            }
        }
        if ((c == '&' or c == '|') and self.offset < self.source.len and self.source[self.offset] == c) {
            self.offset += 1;
            return self.source[start..self.offset];
        }
        if ((c == ':' or c == '~') and self.offset < self.source.len and self.source[self.offset] == '>') {
            self.offset += 1;
            return self.source[start..self.offset];
        }
        // A lone `:` is the slice sentinel, so `[:1]` lexes as `[ : 1 ]`.
        if (c == ':' or c == '<' or c == '>') return self.source[start..self.offset];
        if (c == '|' and self.offset < self.source.len) {
            if (self.source[self.offset] == '>') {
                self.offset += 1;
            } else {
                // Non-ASCII bytes allow Unicode combinator names such as `|σ` and `|φ₁`.
                while (self.offset < self.source.len and (std.ascii.isAlphanumeric(self.source[self.offset]) or self.source[self.offset] >= 0x80)) self.offset += 1;
            }
            return self.source[start..self.offset];
        }
        if (c == '"' or c == '@') {
            while (self.offset < self.source.len) {
                const b = self.source[self.offset];
                self.offset += 1;
                if (c == '"' and b == '"') return self.source[start..self.offset];
                if (b == '\\') {
                    if (self.offset == self.source.len) return error.InvalidEscape;
                    const escaped = self.source[self.offset];
                    self.offset += 1;
                    if (escaped == 'u' and self.offset < self.source.len and self.source[self.offset] == '{') {
                        while (self.offset < self.source.len and self.source[self.offset] != '}') self.offset += 1;
                        if (self.offset == self.source.len) return error.InvalidEscape;
                        self.offset += 1;
                    }
                } else if (c == '@') {
                    const len = try std.unicode.utf8ByteSequenceLength(b);
                    if (self.offset - 1 + len > self.source.len) return error.InvalidCharacterLiteral;
                    self.offset += len - 1;
                }
                if (c == '@') return self.source[start..self.offset];
            }
            return error.UnclosedLiteral;
        }
        if (c == '*' and std.mem.startsWith(u8, self.source[start..], "***")) {
            self.offset = start + 3;
            return self.source[start..self.offset];
        }
        if (c == '*' and self.offset < self.source.len and self.source[self.offset] == '*') {
            self.offset += 1;
            return self.source[start..self.offset];
        }
        if (c == '\\') {
            if (self.offset < self.source.len and self.source[self.offset] == '\\') self.offset += 1;
            return self.source[start..self.offset];
        }
        if (c == '-' and self.offset < self.source.len and self.source[self.offset] == '>') {
            self.offset += 1;
            return self.source[start..self.offset];
        }
        if (c == '+' or c == '/' or (c == '-' and (self.offset == self.source.len or (!std.ascii.isDigit(self.source[self.offset]) and self.source[self.offset] != '.' and !std.mem.startsWith(u8, self.source[self.offset..], "inf") and !std.mem.startsWith(u8, self.source[self.offset..], "∞"))))) return self.source[start..self.offset];
        if (c == '_' and placeholderAt(self.source, start) != null) {
            self.offset = start + placeholderAt(self.source, start).?;
            return self.source[start..self.offset];
        }
        if (std.mem.indexOfScalar(u8, "[],(){}_*=^", c) != null) return self.source[start..self.offset];
        // A lambda keyword is a token of its own after another lambda keyword or a monadic
        // combinator: `clambda` is `c lambda` and `λλ` is `λ λ`, but `count` is one token.
        for ([_][]const u8{ "lambda", "λ", "c", "w", "𝒸", "𝓌" }) |prefix| {
            if (std.mem.startsWith(u8, self.source[start..], prefix) and lambdaAt(self.source, start + prefix.len)) {
                self.offset = start + prefix.len;
                return self.source[start..self.offset];
            }
        }
        while (self.offset < self.source.len) : (self.offset += 1) {
            const b = self.source[self.offset];
            if (b == '`') {
                self.offset += 1;
                break;
            }
            if ((b == '+' or b == '-') and self.offset > start and (self.source[self.offset - 1] == 'e' or self.source[self.offset - 1] == 'E') and (std.ascii.isDigit(c) or c == '-')) continue;
            if (b == '+' or b == '-' or b == '/' or b == '<' or b == '>' or
                (b == '&' and std.mem.startsWith(u8, self.source[self.offset..], "&&"))) break;
            if (b == '_' and (std.ascii.isAlphabetic(c) or c == '&')) continue;
            if (std.ascii.isWhitespace(b) or b == ';' or std.mem.indexOfScalar(u8, "[],(){}_*=^\\\"@$#", b) != null or
                b == '|' or b == ':' or (b == '~' and std.mem.startsWith(u8, self.source[self.offset..], "~>")) or
                std.mem.startsWith(u8, self.source[self.offset..], "∗") or std.mem.startsWith(u8, self.source[self.offset..], "⋆") or
                std.mem.startsWith(u8, self.source[self.offset..], "⟦") or std.mem.startsWith(u8, self.source[self.offset..], "⟧")) break;
        }
        return self.source[start..self.offset];
    }
};

/// Whether a whole lambda keyword starts at `i`: `lambda` or `λ`, not followed by more of a name
/// unless that is another lambda keyword.
fn lambdaAt(source: []const u8, i: usize) bool {
    for ([_][]const u8{ "lambda", "λ" }) |keyword| {
        if (!std.mem.startsWith(u8, source[i..], keyword)) continue;
        const end = i + keyword.len;
        if (end == source.len or lambdaAt(source, end)) return true;
        const b = source[end];
        return !(std.ascii.isAlphanumeric(b) or b >= 0x80 or b == '_' or b == '.' or b == '`');
    }
    return false;
}

/// `_x`, `_y`, `_z`, `_f` and `_g` are placeholders unless the `_` separates strand
/// items, as in `2_x` or `𝕩_y`. Strand placeholders as `_x__y` or `𝕩_𝕪`. `_f` and `_g`
/// may carry their function's arity: `_f1`, `_g2`. Returns the placeholder's length.
fn placeholderAt(source: []const u8, i: usize) ?usize {
    if (i + 1 >= source.len or std.mem.indexOfScalar(u8, "xyzfg", source[i + 1]) == null) return null;
    if (i > 0 and (std.ascii.isAlphanumeric(source[i - 1]) or source[i - 1] >= 0x80)) return null;
    const arity = i + 2 < source.len and (source[i + 1] == 'f' or source[i + 1] == 'g') and (source[i + 2] == '1' or source[i + 2] == '2');
    const end = i + @as(usize, if (arity) 3 else 2);
    if (end < source.len and (std.ascii.isAlphanumeric(source[end]) or source[end] >= 0x80)) return null;
    return end - i;
}
