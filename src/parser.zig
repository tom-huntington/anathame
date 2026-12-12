const std = @import("std");
const Lexer = @import("lexer.zig").Lexer;
const Value = @import("runtime.zig").Value;
const Format = @import("logging.zig").Format;
/// How `Table` splits one argument: into components of rank `dimensions`, or, when that is null,
/// along `leading_axes` leading axes (`.block` 1, `.cell` 2, `.whole` 0: the argument unsplit).
pub const TableSide = struct { dimensions: ?usize = 0, leading_axes: usize = 1 };

pub const Instruction = union(enum) {
    /// `y` is the second argument's component, set only for `Table`, which splits each side by its own.
    component: struct { function: *const Instruction, dimensions: ?usize, leading_axes: usize = 1, type_shape: []const usize = &.{}, y: ?TableSide = null },
    literal: Value,
    variable: []const u8,
    aggregate: struct { items: []const Instruction, tuple: bool = false },
    expression: struct { arguments: []const Instruction, body: []const Instruction },
    dynamic_applied: struct { function: *const Instruction, argument: *const Instruction },
    primitive: []const u8,
    pad: *const Instruction,
    reshape_fill: *const Instruction,
    /// `pickor,fallback`: pick, or `fallback` when an index is out of range.
    pick_or: *const Instruction,
    /// `rotate.fill,amount,fill`: rotate, shifting in `fill` instead of wrapping.
    rotate_fill: *const Instruction,
    partition: *const Instruction,
    split: *const Instruction,
    sort_with: *const Instruction,
    under: struct { transform: *const Instruction, function: *const Instruction, inverse: *const Instruction },
    scan: struct { function: *const Instruction, exclusive: bool = false },
    partials: *const Instruction,
    find: *const Instruction,
    map_scan: struct { function: *const Instruction, identity: f64 },
    map_fold: struct { function: *const Instruction, identity: f64 },
    rows: *const Instruction,
    each: *const Instruction,
    each_fill: *const Instruction,
    /// `Each f` with a dyadic `f`: maps `f` over the elements of `x`, passing the whole `y` to every call.
    /// `Flatmap.tuple` splices tuple results and keeps array results whole, returning a tuple.
    flatmap: struct { function: *const Instruction, tuple: bool = false },
    /// `Fanout [{f g h}]`: x -> [f(x) g(x) h(x)]. `Fanout [{[{f g}] [{h k}]}]`: x -> [[f(x) g(x)] [h(x) k(x)]].
    fanout: []const Instruction,
    /// `[{a b c}]`: the arguments of a HOF taking three or more, such as `Recurse [{base children combine}]`.
    arguments: []const Instruction,
    /// `Match [{"f1" g1 "f2" g2}]`: antiformat with the first format string that matches, then apply its function.
    match: struct { patterns: []const @import("runtime.zig").Value, functions: []const Instruction },
    table: *const Instruction,
    flip: *const Instruction,
    focus: *const Instruction,
    join: *const Instruction,
    switch_fn: struct { yes: *const Instruction, no: *const Instruction },
    /// `Switch [{makeindex f0 f1 ...}]`: call makeindex, then the function it selects, with the same arguments.
    switch_list: struct { index: *const Instruction, branches: []const Instruction, arity: usize },
    /// `Where [{makeindex f0 f1 ...}]`: call every function with the same arguments; each element of the
    /// result is the element of the branch that makeindex's result names at that position.
    where: struct { index: *const Instruction, branches: []const Instruction, arity: usize },
    /// `Piecewise [{f0 f1 ... fn}]`: dyadic; `y` holds n ascending thresholds splitting the reals into n+1
    /// intervals, and the function of the interval the scalar `x` lies in is called on `x`.
    piecewise: []const Instruction,
    unc: *const Instruction,
    unj: *const Instruction,
    uny: *const Instruction,
    /// `Debug f`, `Debug.str f`, `Debug.x.str f`, ...: f, printing its arguments and result.
    debug: struct { function: *const Instruction, x: Format, y: Format, o: Format },
    /// `Assert f`: the identity, failing unless every element of f's result is non-zero.
    assert: *const Instruction,
    /// `Dump f`, `Dump.str f`, ...: the identity, printing f's result on its argument.
    dump: struct { function: *const Instruction, format: Format },
    /// `Print,"msg" f`: print `message` as a string, then call f.
    print: struct { function: *const Instruction, message: @import("runtime.zig").Value },
    /// `Diskcache f`: f, cached on disk under a hash of `code` (the source of f) and the inputs.
    diskcache: struct { function: *const Instruction, code: []const u8 },
    reduce: *const Instruction,
    /// `Accumulate,seed f` keeps the accumulator shape; `Transform,seed f` lets f change it.
    fold: struct { function: *const Instruction, transform: bool },
    /// `Monadicfold,seeds f`: a list-monad fold from a list of states; `f state element` returns a list of next states.
    monadic_fold: *const Instruction,
    map_accum: struct { map: *const Instruction, update: ?*const Instruction },
    /// `Paths [{neighbors goal}]`: Dijkstra from the argument to every node where `goal` is truthy, returning all shortest paths.
    /// `Paths [{neighbors goal heuristic}]`: the same, searched with A* guided by `heuristic`.
    /// `Path [{...}]` (`first`) stops at the first goal reached and returns one shortest path.
    shortest_path: struct { neighbors: *const Instruction, goal: *const Instruction, heuristic: ?*const Instruction = null, first: bool = false },
    recurse: struct { base: *const Instruction, children: *const Instruction, combine: *const Instruction, child_indices: bool = false },
    repeat: struct { first: *const Instruction, second: ?*const Instruction = null, count: ?Value = null, check: bool = false },
    stencil: struct { function: *const Instruction },
    /// `Overlap f`: overlap-add of windows placed at a stride, the inverse of `Stencil`, combining overlapping elements with f.
    overlap: *const Instruction,
    applied: struct { function: *const Instruction, argument: Value },
    tuples: struct { predicate: *const Instruction, function: *const Instruction },
    partial: struct { name: []const u8, argument: Value },
    choices: []const Instruction,
    function_choices: []const Instruction,
    alternative,
    superposition: struct { branches: []const []const Instruction, shape: []const usize, function_alternatives: bool = false },
    combinator: struct { kind: Combinator, yeild: bool = false },
    scope: struct { macro_definition: ?*const Macro = null, parameters: []const Pattern = &.{}, arity: usize, instructions: []const Instruction, default_arguments: ?[]const Value = null, bind_second: bool = false, triadic_index: usize = 0, name: ?[]const u8 = null },
    /// A triadic scope with one argument bound: `f^v` binds the first, `f,v` the last.
    triadic_applied: struct { function: *const Instruction, argument: *const Instruction, leading: bool },
};
// Macro bodies are parsed after their function operands have been substituted.
const Macro = struct {
    name: []const u8,
    source: []const u8,
    names: std.StringHashMapUnmanaged(Instruction),
    operands: usize,
    /// The arity each operand must have, `_f1` or `_f2`; 0 for a bare `_f`, which takes either.
    arities: [2]usize = .{ 0, 0 },
    // Like built-in HOFs, `Hof,3 f` is `{Hof f},3`: it binds the trailing
    // argument of the dyadic function the HOF makes.
    argument: ?Instruction = null,
};
pub const Pattern = union(enum) {
    name: []const u8,
    rest: []const u8,
    items: []const Pattern,
    extractor: struct { function: Instruction, pattern: *const Pattern },
};

/// The standard library: built-in definitions, written with the same syntax as user definitions and
/// parsed once into the names table; one used by another (`total` uses `sum`)
/// is defined first. A `.comp` in the body takes the suffix of the call
/// (`combinations.vec`), or none. fmt lists the ones a file uses.
pub const stdlib = std.StaticStringMap([]const u8).initComptime(.{
    .{ "Filter", "Lambda\\ _f1 |s keep.comp" },
    .{ "Fix", "Lambda Repeat.comp,inf _f" },
    .{ "Eachl", "Lambda Table.comp.whole _f2" },
    .{ "Eachr", "Lambda Table.whole.comp _f2" },
    .{ "Pairwise", "Lambda Stencil,2 _f" },
    .{ "Replaceif", "Lambda \\lambda Each.comp _f1 |s Switchuiua identity kite,_y" },
    .{ "Sort.by", "Lambda\\ _f1 rise |s select" },
    .{ "Select", "Lambda Switch.comp [{_f2 kestrel kite}]" },
    .{ "combinations", "\\lambda Tuples.comp,_y less" },
    .{ "all", "Accumulate,1 and" },
    .{ "any", "Accumulate,0 or" },
    .{ "sum", "Accumulate.comp,0 add" },
    .{ "total", "\\ deshape sum" },
    .{ "product", "Reduce mul" },
    .{ "lines", "split,@\\n" },
    .{ "inc", "add,1" },
    .{ "dec", "sub,1" },
    .{ "differences", "Stencil.comp,2 Flip sub" },
    .{ "counts", "\\ sort unkeep" },
    .{ "rsub", "Flip sub" },
    .{ "dot_product", "InnerProduct add mul" },
    .{ "half", "div,2" },
    .{ "sqrt", "power,0.5" },
    .{ "min_index", "\\Reduce.comp min |s indexin" },
    .{ "rank", "\\ shape length" },
    .{ "window", "\\lambda Stencil,_y id" },
    .{
        "paragraphs",
        \\split,"\n\n" 
    },
    .{ "symmetric_difference", "\\\\ difference |phi1 Flip difference join" },
    .{ "triu", "\\lambda iota Unc {sub,_y |d less_eq}" },
    .{ "prepend", "Flip adjoin.comp" },
    .{ "cons", "Flip adjoin.comp" },
});

fn defineStd(a: std.mem.Allocator, name: []const u8, names: *std.StringHashMapUnmanaged(Instruction)) !void {
    if (names.contains(name)) return;
    const body = stdlib.get(name).?;
    var lexer: Lexer = .{ .source = body };
    while (try lexer.next()) |token| if (stdlib.has(token)) try defineStd(a, token, names);
    try define(a, name, body, names);
}

/// The outermost source being parsed, so errors can name the line they occurred on.
var error_source: ?[]const u8 = null;
/// Set once an ExpectedFunction has been reported, so enclosing bindings do not report it again.
var expected_function_reported = false;

/// Print `message`, then the line of `error_source` that `span` lies on with a caret under `span`.
pub fn reportAt(span: []const u8, comptime message: []const u8, args: anytype) void {
    // Outside `parse` (e.g. the formatter's pre-pass) stay quiet: `parse` reports the error again with its line.
    const source = error_source orelse return;
    const token = std.mem.trim(u8, span, " \t\r\n");
    std.debug.print(message, args);
    const base = @intFromPtr(source.ptr);
    const at = @intFromPtr(token.ptr);
    if (at < base or at + token.len > base + source.len) return;
    const offset = at - base;
    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..offset], '\n')) |n| n + 1 else 0;
    const line_end = std.mem.indexOfScalarPos(u8, source, offset, '\n') orelse source.len;
    const line = std.mem.trimEnd(u8, source[line_start..line_end], "\r");
    const line_number = std.mem.count(u8, source[0..line_start], "\n") + 1;
    const column_bytes = offset - line_start;
    const column = std.unicode.utf8CountCodepoints(line[0..@min(column_bytes, line.len)]) catch column_bytes;
    const width_bytes = @min(token.len, line.len -| column_bytes);
    const width = @max(1, std.unicode.utf8CountCodepoints(line[column_bytes..][0..width_bytes]) catch width_bytes);
    std.debug.print("  {d} | {s}\n", .{ line_number, line });
    const digits = std.math.log10_int(line_number) + 1;
    for (0..digits + 2) |_| std.debug.print(" ", .{});
    std.debug.print(" | ", .{});
    for (0..column) |_| std.debug.print(" ", .{});
    for (0..width) |_| std.debug.print("^", .{});
    std.debug.print("\n", .{});
}

pub fn parse(a: std.mem.Allocator, source: []const u8) ![]const Instruction {
    const outermost = error_source == null;
    if (outermost) {
        error_source = source;
        expected_function_reported = false;
    }
    defer if (outermost) {
        error_source = null;
    };
    var lexer: Lexer = .{ .source = source };
    var names: std.StringHashMapUnmanaged(Instruction) = .empty;
    defer names.deinit(a);
    for (stdlib.keys()) |name| try defineStd(a, name, &names);
    while (true) {
        const start = lexer.offset;
        const name = (try lexer.next()) orelse break;
        var equals = try lexer.next();
        // `name env=` defines a constant from the environment variable called `name`.
        const from_env = equals != null and std.mem.eql(u8, equals.?, "env");
        if (from_env) equals = try lexer.next();
        if (equals == null or !std.mem.eql(u8, equals.?, "=")) {
            lexer.offset = start;
            break;
        }
        if (!validDefinitionName(name) or @import("primitives.zig").known(name) or
            std.mem.eql(u8, name, "tup"))
        {
            std.debug.print("Invalid function name '{s}'\n", .{name});
            return error.InvalidFunctionName;
        }
        if (names.contains(name)) return error.DuplicateFunctionName;
        if (from_env) {
            try names.put(a, name, .{ .literal = try environmentLiteral(a, name) });
            continue;
        }
        const body_start = lexer.offset;
        var depth: usize = 0;
        while (true) {
            const before = lexer.offset;
            const token = (try lexer.next()) orelse break;
            if (depth == 0 and std.mem.indexOfScalar(u8, source[before .. lexer.offset - token.len], '\n') != null) {
                lexer.offset = before;
                break;
            }
            if (isOpen(token)) depth += 1;
            if (isClose(token)) {
                if (depth == 0) return error.UnexpectedClose;
                depth -= 1;
            }
        }
        try define(a, name, source[body_start..lexer.offset], &names);
    }
    return sequence(a, &lexer, null, false, true, &names);
}

/// Parse the value of the environment variable `name` as one literal.
fn environmentLiteral(a: std.mem.Allocator, name: []const u8) anyerror!Value {
    const text = try @import("environment.zig").get(a, name);
    defer a.free(text);
    const instructions = try parse(a, text);
    if (instructions.len != 1 or instructions[0] != .literal) return error.ExpectedLiteral;
    return instructions[0].literal;
}

fn isKeyword(token: []const u8, keyword: []const u8) bool {
    return std.mem.eql(u8, fmt.lambdaName(token), keyword);
}

fn isScopeOpener(lexer: *const Lexer, token: []const u8, names: *const std.StringHashMapUnmanaged(Instruction)) bool {
    return std.mem.eql(u8, token, "(") or std.mem.eql(u8, token, "{") or
        std.mem.eql(u8, token, "\\") or std.mem.eql(u8, token, "\\\\") or
        isKeyword(token, "lambda") or isPrefixCombinator(lexer, token, names);
}

// HOFs are `Name =Lambda <scope>` using `_f` (and `_g` for dyadic HOFs). Their
// title case names have one word when monadic, two when dyadic.
fn define(a: std.mem.Allocator, name: []const u8, source_body: []const u8, names: *std.StringHashMapUnmanaged(Instruction)) !void {
    var head: Lexer = .{ .source = source_body };
    const first = try head.next();
    const is_lambda = first != null and isKeyword(first.?, "Lambda");
    const macro_source = if (is_lambda) source_body[head.offset..] else source_body;
    var placeholders: Lexer = .{ .source = macro_source };
    var used: [2]bool = .{ false, false };
    var arities: [2]?usize = .{ null, null };
    var has_comp = false;
    while (try placeholders.next()) |token| {
        if (isKeyword(token, "Lambda")) return error.InvalidSyntax;
        has_comp = has_comp or hasComponentPlaceholder(token);
        const placeholder = fmt.lambdaName(token);
        if (placeholder.len < 2 or placeholder[0] != '_' or (placeholder[1] != 'f' and placeholder[1] != 'g')) continue;
        if (placeholder.len > 3 or (placeholder.len == 3 and placeholder[2] != '1' and placeholder[2] != '2')) continue;
        const operand: usize = if (placeholder[1] == 'f') 0 else 1;
        const arity: usize = if (placeholder.len == 3) placeholder[2] - '0' else 0;
        if (arities[operand]) |previous| if (previous != arity) {
            std.debug.print("Invalid definition of '{s}': `{s}` and `{s}{s}` disagree on the arity of its function; use the same placeholder throughout.\n", .{ name, placeholder, placeholder[0..2], if (previous == 0) "" else if (previous == 1) "1" else "2" });
            return error.InvalidSyntax;
        };
        arities[operand] = arity;
        used[operand] = true;
    }
    const has_f = used[0];
    const has_g = used[1];
    const is_hof = std.ascii.isUpper(name[0]);
    var words: usize = 0;
    for (name) |c| words += @intFromBool(std.ascii.isUpper(c));
    if (is_hof != is_lambda or is_lambda != has_f or (has_g and !has_f) or (is_hof and words != @as(usize, if (has_g) 2 else 1))) {
        std.debug.print("Invalid definition of '{s}': a higher order function is written `Name = Lambda ... _f` (monadic, one title case word)\nor `TwoWords = Lambda ... _f ... _g` (dyadic), with a scope after `Lambda` when the body combines functions: `Lambda\\ ...`; other names are lowercase and use no placeholders.\n", .{name});
        return error.InvalidFunctionName;
    }
    if (is_hof or has_comp) {
        if (std.mem.trim(u8, macro_source, " \t\r\n").len == 0) return error.InvalidSyntax;
        const macro = try a.create(Macro);
        macro.* = .{ .name = name, .source = macro_source, .names = try names.clone(a), .operands = if (has_g) 2 else if (has_f) 1 else 0, .arities = .{ arities[0] orelse 0, arities[1] orelse 0 } };
        try names.put(a, name, .{ .scope = .{ .arity = 0, .instructions = &.{}, .macro_definition = macro } });
        return;
    }
    var body_lexer: Lexer = .{ .source = source_body, .function_name = name };
    const declaration = (try body_lexer.next()) orelse return error.InvalidSyntax;
    const is_function = isScopeOpener(&body_lexer, declaration, names);
    body_lexer.offset = 0;
    const body = try sequence(a, &body_lexer, null, false, true, names);
    // A single function of known arity, such as `sub,1` or `Stencil,2 Flip sub`, needs no scope;
    // a combination of functions does: `name =\ ...`.
    const definition: Instruction = if (is_function) blk: {
        // A scope with its argument bound, as in `{Eachr f},v`, is still one function.
        if (try singleFunction(a, body)) |function| break :blk function;
        if (body.len != 1 or body[0] != .scope) {
            reportAt(source_body, "Invalid definition of '{s}': `{s}` opens a scope, but the body is {d} items rather than one function.\nTo declare a combination of functions, open a scope for the whole body: `{s} =\\ ...` (monadic) or `{s} =\\\\ ...` (dyadic)\n", .{ name, declaration, body.len, name, name });
            return error.InvalidSyntax;
        }
        break :blk body[0];
    } else if (body.len == 1 and (body[0] == .literal or (body[0] == .scope and body[0].scope.default_arguments != null))) body[0]
    // A standard-library HOF applied to its operand, as in `Eachl \\ ...`, expands to a scope of known arity.
    else if (body.len == 1 and body[0] == .scope and body[0].scope.macro_definition == null) body[0] else (try singleFunction(a, body)) orelse {
        reportAt(source_body, "Invalid declaration for '{s}': expected a constant, a single function, or a combination of functions with an explicit arity.\nTo declare a unary function, write: {s} =\\ {s} ...\n", .{ name, name, declaration });
        return error.InvalidSyntax;
    };
    var named = definition;
    if (named == .scope and named.scope.default_arguments == null) named.scope.name = name;
    try names.put(a, name, named);
}

fn arityWord(arity: usize) []const u8 {
    return switch (arity) {
        1 => "monadic",
        2 => "dyadic",
        3 => "triadic",
        else => "nullary",
    };
}

/// The definition a single function body stands for, or null if `body` is not one.
/// A primitive or partial is kept as itself, so ApplyUnder sees through `dec`; a HOF
/// result is stored as a scope, so the name binds `,` and HOF operands like one.
fn singleFunction(a: std.mem.Allocator, body: []const Instruction) !?Instruction {
    if (body.len != 1 or body[0] == .scope) return null;
    if (body[0] == .primitive or body[0] == .partial) return body[0];
    const arity = @import("runtime.zig").functionArity(body[0]) orelse return null;
    return .{ .scope = .{ .arity = arity, .instructions = try a.dupe(Instruction, body) } };
}

pub fn parseProgram(a: std.mem.Allocator, source: []const u8) !Instruction {
    const instructions = try parse(a, source);
    if (instructions.len > 1) {
        const code = std.mem.trim(u8, source, " \t\r\n");
        std.debug.print("A combination of functions needs a scope that declares its arity: is the code missing a `\\`, `\\\\`, `(...)` or `{{...}}`?\nMonadic: `\\ {s}` or `({s})`\nDyadic:  `\\\\ {s}` or `{{{s}}}`\n", .{ code, code, code, code });
    }
    if (instructions.len != 1) return error.InvalidSyntax;
    if (isTriadic(instructions[0])) return error.WrongNumberOfArguments;
    if (instructions[0] == .scope) return instructions[0];
    // A lone function such as `keep` or `take,3` needs no scope declaration: its arity is known.
    if (instructions[0] == .literal) return error.InvalidSyntax;
    const arity = @import("runtime.zig").functionArity(instructions[0]) orelse return error.InvalidSyntax;
    return .{ .scope = .{ .arity = arity, .instructions = instructions } };
}

// Substitute only dotted placeholder segments in identifier tokens, preserving literals.
fn hasComponentPlaceholder(token: []const u8) bool {
    if (token.len == 0 or !std.ascii.isAlphabetic(token[0])) return false;
    var parts = std.mem.splitScalar(u8, token, '.');
    _ = parts.next();
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "comp")) return true;
    }
    return false;
}

fn sourceHasComponentPlaceholder(source: []const u8) bool {
    var lexer: Lexer = .{ .source = source };
    while (lexer.next() catch return false) |token| {
        if (hasComponentPlaceholder(token)) return true;
    }
    return false;
}

fn substituteComponent(a: std.mem.Allocator, source: []const u8, suffix: []const u8) ![]const u8 {
    var output: std.ArrayList(u8) = .empty;
    var lexer: Lexer = .{ .source = source };
    var copied: usize = 0;
    while (try lexer.next()) |token| {
        if (!hasComponentPlaceholder(token)) continue;
        const start = lexer.offset - token.len;
        try output.appendSlice(a, source[copied..start]);
        var parts = std.mem.splitScalar(u8, token, '.');
        const name = parts.next().?;
        try output.appendSlice(a, name);
        while (parts.next()) |part| {
            if (std.mem.eql(u8, part, "comp")) {
                // `Table` reads its components by position, so an absent one must still hold its place.
                try output.appendSlice(a, if (suffix.len == 0 and std.mem.eql(u8, name, "Table")) ".r" else suffix);
            } else {
                try output.append(a, '.');
                try output.appendSlice(a, part);
            }
        }
        copied = lexer.offset;
    }
    try output.appendSlice(a, source[copied..]);
    return output.toOwnedSlice(a);
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or !std.ascii.isAlphabetic(name[0])) return false;
    for (name[1..]) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return true;
}

fn validDefinitionName(name: []const u8) bool {
    if (!validName(name)) return false;
    if (std.ascii.isUpper(name[0])) {
        // TitleCase: capitalized words, without underscores or acronyms.
        for (name, 0..) |c, i| {
            if (c == '_') return false;
            if (i > 0 and std.ascii.isUpper(c) and std.ascii.isUpper(name[i - 1])) return false;
        }
    } else {
        for (name, 0..) |c, i| {
            if (std.ascii.isUpper(c)) return false;
            if (c == '_' and (i == name.len - 1 or name[i - 1] == '_')) return false;
        }
    }
    return true;
}

const fmt = @import("fmt.zig");
const Combinator = enum { n, nu, s, sig, b, phi, psi, d, delta, d2, phi1, x, chi, w, c };

// The monadic combinators take one dyadic function and are only written prefix:
// w{f} = x -> f(x, x), c{f} = x y -> f(y, x).
fn isMonadicCombinator(kind: Combinator) bool {
    return kind == .w or kind == .c;
}

// comb( or comb{ directly after a combinator name starts a prefix-combinator scope.
// The monadic combinators `w` and `c` are always prefix combinators and take a dyadic scope:
// w{, w\\ or a placeholder lambda, as in w lambda\ or w\lambda.
fn isPrefixCombinator(lexer: *const Lexer, token: []const u8, names: *const std.StringHashMapUnmanaged(Instruction)) bool {
    const kind = std.meta.stringToEnum(Combinator, fmt.asciiName(token)) orelse return false;
    if (isMonadicCombinator(kind)) return true;
    if (names.contains(token)) return false;
    const rest = lexer.source[lexer.offset..];
    return std.mem.startsWith(u8, rest, "(") or std.mem.startsWith(u8, rest, "{");
}

fn isOpen(token: []const u8) bool {
    return std.mem.eql(u8, token, "(") or std.mem.eql(u8, token, "{") or std.mem.eql(u8, token, "[") or std.mem.eql(u8, token, "⟦");
}

/// The end of the line from `lexer`'s offset, or of the enclosing bracket if that comes first.
fn itemEnd(start: Lexer) !usize {
    var lexer = start;
    var depth: usize = 0;
    while (true) {
        const before = lexer.offset;
        const token = (try lexer.next()) orelse return lexer.source.len;
        if (depth == 0 and std.mem.indexOfScalar(u8, lexer.source[before .. lexer.offset - token.len], '\n') != null) return before;
        if (isOpen(token)) depth += 1;
        if (isClose(token)) {
            if (depth == 0) return lexer.offset - token.len;
            depth -= 1;
        }
    }
}

fn isClose(token: []const u8) bool {
    return std.mem.eql(u8, token, ")") or std.mem.eql(u8, token, "}") or std.mem.eql(u8, token, "]") or std.mem.eql(u8, token, "⟧");
}

/// A function body without parameters is tacit: a bare value in it is an error.
fn rejectLiterals(lexer: *const Lexer, function_start: usize, body: []const Instruction) !void {
    for (body) |instruction| if (instruction == .literal) {
        std.debug.print("Combinator expects a list of functions but encountered a value in '{s}'.\nBind a value as an argument with `f,v` (second argument) or `f^v` (first argument).\nFunction: {s}\n", .{
            lexer.function_name orelse "<anonymous>",
            std.mem.trim(u8, lexer.source[function_start..lexer.offset], " \t\r\n"),
        });
        return error.ExpectedFunction;
    };
}

fn sequence(a: std.mem.Allocator, lexer: *Lexer, close: ?[]const u8, implicit: bool, root: bool, names: *const std.StringHashMapUnmanaged(Instruction)) anyerror![]const Instruction {
    const argument_list = lexer.argument_list;
    lexer.argument_list = false;
    var result: std.ArrayList(Instruction) = .empty;
    // The source text of each item in `result`, so `Diskcache` can key on the code of its operand.
    var spans: std.ArrayList([]const u8) = .empty;
    var item_start = lexer.offset;
    while (try lexer.next()) |next_token| : (try syncSpans(a, &spans, result.items.len, lexer.source, &item_start, lexer.offset)) {
        var token = next_token;
        // Prefix combinators: comb(a b c) == (a |comb b c), comb{a b c} == {a |comb b c}.
        var prefix_combinator: ?Combinator = null;
        if (isPrefixCombinator(lexer, token, names)) {
            const kind = std.meta.stringToEnum(Combinator, fmt.asciiName(token)).?;
            prefix_combinator = kind;
            const combinator_name = token;
            token = (try lexer.next()) orelse "";
            if (isMonadicCombinator(kind) and !std.mem.eql(u8, token, "{") and !std.mem.eql(u8, token, "\\\\") and
                !std.mem.eql(u8, token, "\\") and !isKeyword(token, "lambda"))
            {
                reportAt(combinator_name, "The combinator {s} takes one dyadic function and is written prefix: `{s}\\\\ ...`, `{s}{{...}}`, `{s} lambda\\ ...` or `{s}\\lambda ...`.\n", .{ @tagName(kind), @tagName(kind), @tagName(kind), @tagName(kind), @tagName(kind) });
                return error.InvalidSyntax;
            }
        }
        const yeild = std.mem.eql(u8, token, "~>");
        const combinator_token = if (yeild) (try lexer.next()) orelse return error.ExpectedFunction else token;
        if (combinator_token[0] == '|') if (std.meta.stringToEnum(Combinator, fmt.asciiName(combinator_token[1..]))) |kind| {
            if (isMonadicCombinator(kind)) {
                std.debug.print("The combinator {s} takes one dyadic function and is written prefix: `{s}\\\\ ...` or `{s}{{...}}`.\n", .{ @tagName(kind), @tagName(kind), @tagName(kind) });
                return error.InvalidSyntax;
            }
            if (result.items.len == 0 or result.items[result.items.len - 1] == .combinator) return error.ExpectedFunction;
            try result.append(a, .{ .combinator = .{ .kind = kind, .yeild = yeild } });
            continue;
        };
        if (yeild) {
            reportAt(combinator_token, "Expected a combinator such as `|on` after `~>`, found `{s}`.\n", .{combinator_token});
            return error.ExpectedFunction;
        }
        if (result.items.len > 0 and result.items[result.items.len - 1] == .combinator and
            (isClose(token) or std.mem.eql(u8, token, "|>"))) return error.ExpectedFunction;
        if (std.mem.eql(u8, token, "|>") or std.mem.eql(u8, token, ":>")) {
            if (result.items.len < 1 or result.items.len > 2) return error.WrongNumberOfArguments;
            const defaults = std.mem.eql(u8, token, ":>");
            if (defaults) {
                var look = lexer.*;
                const opener = (try look.next()) orelse return error.ExpectedFunction;
                if (!std.mem.eql(u8, opener, "\\") and !std.mem.eql(u8, opener, "\\\\") and
                    !std.mem.eql(u8, opener, "{") and !std.mem.eql(u8, opener, "(") and !isKeyword(opener, "lambda")) return error.ExpectedFunction;
                const arguments = try a.alloc(Value, result.items.len);
                for (result.items, arguments) |item, *argument| {
                    if (item != .literal) return error.ExpectedLiteral;
                    argument.* = item.literal;
                }
                const body = try sequence(a, lexer, close, implicit, root, names);
                if (body.len != 1 or body[0] != .scope) return error.ExpectedFunction;
                var application = body[0];
                if (application.scope.arity != arguments.len) return error.WrongNumberOfArguments;
                try validateCombinatorArity(application.scope.instructions, arguments.len);
                application.scope.default_arguments = arguments;
                return a.dupe(Instruction, &.{application});
            }
            for (result.items) |item| if (!isValue(item)) return error.ExpectedLiteral;
            const body = try sequence(a, lexer, close, implicit, root, names);
            if (body.len == 0) return error.ExpectedFunction;
            try validateCombinatorArity(body, result.items.len);
            return a.dupe(Instruction, &.{try foldValue(a, .{ .expression = .{ .arguments = try result.toOwnedSlice(a), .body = body } })});
        }
        if (isClose(token)) {
            if (close == null or !std.mem.eql(u8, token, close.?)) return error.InvalidSyntax;
            if (implicit) lexer.offset -= token.len;
            return bindFunctions(a, result.items, !root, spans.items, argument_list);
        }
        const monadic = std.mem.eql(u8, token, "(") or std.mem.eql(u8, token, "\\");
        const dyadic = std.mem.eql(u8, token, "{") or std.mem.eql(u8, token, "\\\\");
        const placeholder_form = try placeholderLambdaForm(lexer, token);
        const placeholder_lambda = placeholder_form != null;
        if (monadic or dyadic or placeholder_lambda) {
            const function_start = lexer.offset - token.len;
            const is_implicit = placeholder_lambda or token[0] == '\\';
            const end = if (is_implicit) close else if (monadic) ")" else "}";
            var local_names = try names.clone(a);
            defer local_names.deinit(a);
            // An implicit lambda runs to the end of the argument list, so it must be the last item:
            // on later lines it would swallow the other items. Write it in parentheses instead.
            if (argument_list and is_implicit) {
                var look = lexer.*;
                look.offset = try itemEnd(lexer.*);
                if (try look.next()) |next| if (!isClose(next)) {
                    reportAt(next, "InvalidSyntax: an implicit lambda in an argument list runs to the list's end, so it would swallow `{s}`; write the lambda in parentheses: `(\\ ... -> ...)`.\n", .{next});
                    return error.InvalidSyntax;
                };
            }
            const parameters_start = lexer.offset;
            const parameters = if (placeholder_form) |form| try placeholderParameters(a, form, lexer.*, &local_names) else try lambdaParameters(a, lexer, &local_names);
            const parameters_end = lexer.offset;
            // A dyadic scope with one parameter is curried: its body is a monadic function
            // applied to the second argument, so `\\ a -> f g` needs no `\` after `->`.
            // `lambda\` is `\\ _x ->`; `\lambda` is the same with `_y` and its arguments flipped.
            // `lambda\\`, `\lambda\` and `\\lambda` are triadic: their body is a dyadic function of
            // the other two arguments. They must be partially applied, `f,v` or `f^v`, to be used.
            const triadic = placeholder_form != null and placeholder_form.?.isTriadic();
            const curried = if (placeholder_form) |form| form == .curry_x or form == .curry_y or triadic else dyadic and parameters.len == 1;
            const body_arity: usize = if (triadic) 2 else 1;
            var body = try sequence(a, lexer, end, is_implicit, false, &local_names);
            if (body.len == 0) return error.InvalidSyntax;
            if (curried) {
                try rejectLiterals(lexer, function_start, body);
                try validateScopeArity(body, body_arity, lexer.source[function_start..lexer.offset]);
                body = try a.dupe(Instruction, &.{.{ .scope = .{ .arity = body_arity, .instructions = body } }});
            }
            // A monadic combinator wraps the whole scope (below), so its scope may take parameters.
            const monadic_combinator = prefix_combinator != null and isMonadicCombinator(prefix_combinator.?);
            if (prefix_combinator) |kind| if (!monadic_combinator) {
                if (parameters.len != 0) return error.InvalidSyntax;
                body = try insertPrefixCombinator(a, body, kind);
            };
            // Other parameterized bodies are value expressions.
            if (parameters.len != 0 and !curried) {
                for (body) |instruction| if (!isValue(instruction)) {
                    if (placeholder_lambda) {
                        std.debug.print("The body of `lambda` or `lambda lambda` is a value expression; a monadic function body is written `lambda\\ ...` (applied to the second argument) or `\\lambda ...` (applied to the first).\n", .{});
                    } else std.debug.print("The body of a lambda taking all its arguments as parameters is a value expression; a dyadic scope with one parameter, `\\\\ a -> ...`, has a function body.\n", .{});
                    return error.ExpectedLiteral;
                };
            }
            if (parameters.len == 0) try rejectLiterals(lexer, function_start, body);
            var arity: usize = if (monadic or placeholder_form == .value_x) 1 else 2;
            // A lambda returning a unary function consumes its remaining argument.
            // Keep the nested scope so its parameters and outer captures stay intact.
            const returns_function = curried;
            if (returns_function) arity = body_arity + 1;
            if (parameters.len != 0 and parameters.len != arity and !returns_function) {
                std.debug.print("Wrong number of arguments in function '{s}': expected {d}, actual {d}.\nArguments (parameter patterns): {s}\nFunction: {s}\n", .{
                    lexer.function_name orelse "<anonymous>",
                    arity,
                    parameters.len,
                    std.mem.trim(u8, lexer.source[parameters_start .. parameters_end - 2], " \t\r\n"),
                    std.mem.trim(u8, lexer.source[function_start..lexer.offset], " \t\r\n"),
                });
                return error.WrongNumberOfArguments;
            }
            try validateScopeArity(body, if (returns_function) body_arity else arity, lexer.source[function_start..lexer.offset]);
            const scope: Instruction = .{ .scope = .{
                .parameters = parameters,
                .arity = arity,
                .instructions = body,
                .bind_second = placeholder_form == .curry_y,
                .triadic_index = if (triadic) placeholder_form.?.triadicIndex() else 0,
            } };
            if (monadic_combinator) {
                // `w\ f` is monadic: its scope declares the arity of f.
                const kind = prefix_combinator.?;
                if (arity != 2) return error.WrongNumberOfArguments;
                try result.append(a, .{ .scope = .{
                    .arity = if (kind == .w) 1 else 2,
                    .instructions = try a.dupe(Instruction, &.{ .{ .combinator = .{ .kind = kind } }, scope }),
                } });
                continue;
            }
            try result.append(a, scope);
            continue;
        }
        if (std.mem.eql(u8, token, "^")) {
            // `f^v` binds the first argument: x -> f(v, x).
            const previous = if (result.items.len == 0) return error.ExpectedFunction else &result.items[result.items.len - 1];
            if (isValue(previous.*) or previous.* == .combinator or previous.* == .alternative) return error.ExpectedFunction;
            if (isTriadic(previous.*)) {
                try bindTriadic(a, lexer, names, previous, true);
                continue;
            }
            // `^` arguments fill from the start and `,` arguments from the end:
            // `pad^a,f` is x -> pad(a, x, f), the same as `pad,f^a`.
            const filled_name: ?[]const u8 = if (previous.* == .primitive and isFilledTriadic(previous.primitive)) previous.primitive else null;
            if (filled_name == null and @import("runtime.zig").functionArity(previous.*) != 2) return error.WrongNumberOfArguments;
            const argument = (try lexer.next()) orelse {
                reportAt(token, "ExpectedLiteral: `^` expects a value to bind as the first argument, but found the end of the input\n", .{});
                return error.ExpectedLiteral;
            };
            const parsed_argument = (try valueExpression(a, lexer, argument, names, caret_argument)) orelse {
                reportAt(argument, "ExpectedLiteral: `^` expects a value to bind as the first argument, but found `{s}`\n", .{argument});
                if (isKeyword(argument, "_x") or isKeyword(argument, "_y") or isKeyword(argument, "_z")) std.debug.print("`{s}` is a placeholder: it is only defined in the body of a placeholder lambda (`lambda`, `lambda\\`, `\\lambda`, ...).\n", .{argument});
                return error.ExpectedLiteral;
            };
            if (filled_name) |name| {
                const separator = try lexer.next();
                if (separator == null or !std.mem.eql(u8, separator.?, ",")) {
                    std.debug.print("`{s}^v` binds its first argument; its fill, the last, must follow: `{s}^v,fill`.\n", .{ name, name });
                    return error.WrongNumberOfArguments;
                }
                const fill_token = (try lexer.next()) orelse return error.ExpectedLiteral;
                const fill = try a.create(Instruction);
                fill.* = (try valueExpression(a, lexer, fill_token, names, 0)) orelse return error.ExpectedLiteral;
                previous.* = filledTriadic(name, fill);
            }
            const function = try a.create(Instruction);
            function.* = previous.*;
            const flipped = try a.create(Instruction);
            flipped.* = .{ .flip = function };
            const bound = try a.create(Instruction);
            bound.* = parsed_argument;
            previous.* = .{ .dynamic_applied = .{ .function = flipped, .argument = bound } };
            continue;
        }
        if (std.mem.eql(u8, token, ",")) {
            if (result.items.len == 0) return error.ExpectedFunction;
            const previous = &result.items[result.items.len - 1];
            if (previous.* == .scope and previous.scope.macro_definition != null) {
                const macro = previous.scope.macro_definition.?;
                if (macro.operands == 0 or macro.argument != null) return error.WrongNumberOfArguments;
                const argument = (try lexer.next()) orelse return error.ExpectedLiteral;
                const specialized = try a.create(Macro);
                specialized.* = macro.*;
                specialized.argument = (try valueExpression(a, lexer, argument, names, 0)) orelse return error.ExpectedLiteral;
                previous.scope.macro_definition = specialized;
                continue;
            }
            if (isTriadic(previous.*)) {
                try bindTriadic(a, lexer, names, previous, false);
                continue;
            }
            const selected_component = if (previous.* == .component) previous.component else null;
            if (selected_component) |c| previous.* = c.function.*;
            const name = if (previous.* == .primitive) previous.primitive else "";
            if (previous.* != .primitive and previous.* != .scope and previous.* != .pad and previous.* != .reshape_fill and previous.* != .pick_or and previous.* != .rotate_fill and previous.* != .triadic_applied) return error.ExpectedFunction;
            if (previous.* == .scope and previous.scope.arity != 2) {
                reportAt(token, "WrongNumberOfArguments: `,` binds the right argument of a dyadic function, but the scope before it has arity {d} (in `{s}`)\n", .{ previous.scope.arity, lexer.function_name orelse "<anonymous>" });
                return error.WrongNumberOfArguments;
            }
            const is_filled = previous.* == .primitive and isFilledTriadic(name);
            if (previous.* == .primitive and !is_filled) {
                const arity = try @import("primitives.zig").requireArity(name);
                if (arity != 2) {
                    reportAt(token, "WrongNumberOfArguments: `,` binds the right argument of a dyadic function, but `{s}` has arity {d} (in `{s}`)\n", .{ name, arity, lexer.function_name orelse "<anonymous>" });
                    return error.WrongNumberOfArguments;
                }
            }
            const raw_argument = (try lexer.next()) orelse return error.ExpectedLiteral;
            // Regex pattern literals preserve backslashes for the regex parser: `regex.ismatch,"\d+"`.
            const argument = if (std.mem.startsWith(u8, name, "regex.") and raw_argument[0] == '"') try std.mem.replaceOwned(u8, a, raw_argument, "\\", "\\\\") else raw_argument;
            const parsed_argument = (try valueExpression(a, lexer, argument, names, 0)) orelse return error.ExpectedLiteral;
            if (is_filled) {
                const fill = try a.create(Instruction);
                fill.* = parsed_argument;
                const last = try nextCommaArgument(a, lexer, names);
                if (last) |value| fill.* = value;
                previous.* = filledTriadic(name, fill);
                // `f,a,b` is x -> f(x, a, b): with a second `,`, the first argument is the middle one.
                if (last != null) try bindMiddle(a, previous, parsed_argument);
                continue;
            }
            const function = try a.create(Instruction);
            function.* = previous.*;
            if (parsed_argument != .literal) {
                const arg = try a.create(Instruction);
                arg.* = parsed_argument;
                previous.* = .{ .dynamic_applied = .{ .function = function, .argument = arg } };
                if (selected_component) |c| {
                    const selected = try a.create(Instruction);
                    selected.* = previous.*;
                    previous.* = .{ .component = .{ .function = selected, .dimensions = c.dimensions, .leading_axes = c.leading_axes, .type_shape = c.type_shape, .y = c.y } };
                }
                continue;
            }
            const value = parsed_argument.literal;
            var choices: std.ArrayList(Instruction) = .empty;
            try choices.append(a, if (name.len != 0) .{ .partial = .{ .name = name, .argument = value } } else .{ .applied = .{ .function = function, .argument = value } });
            while (true) {
                const offset = lexer.offset;
                const separator = try lexer.next();
                if (separator == null or !(std.mem.eql(u8, separator.?, "***") or std.mem.eql(u8, separator.?, "⋆"))) {
                    lexer.offset = offset;
                    break;
                }
                const next = (try lexer.next()) orelse return error.ExpectedLiteral;
                const choice = (try strand(a, lexer, next, names)) orelse return error.ExpectedLiteral;
                try choices.append(a, if (name.len != 0) .{ .partial = .{ .name = name, .argument = choice } } else .{ .applied = .{ .function = function, .argument = choice } });
            }
            if (selected_component) |c| {
                for (choices.items) |*choice| {
                    const selected = try a.create(Instruction);
                    selected.* = choice.*;
                    choice.* = .{ .component = .{ .function = selected, .dimensions = c.dimensions, .leading_axes = c.leading_axes, .type_shape = c.type_shape, .y = c.y } };
                }
            }
            previous.* = if (choices.items.len == 1) choices.items[0] else .{ .choices = try choices.toOwnedSlice(a) };
            continue;
        }
        if (std.mem.eql(u8, token, "**") or std.mem.eql(u8, token, "∗")) {
            try result.append(a, .alternative);
            continue;
        }
        if (std.mem.eql(u8, token, "]")) return error.UnexpectedClose;
        if (std.mem.eql(u8, token, "⟧")) return error.UnexpectedClose;
        if (std.mem.eql(u8, token, "⟦") or (std.mem.eql(u8, token, "[") and std.mem.startsWith(u8, lexer.source[lexer.offset..], "{"))) {
            try result.append(a, try argumentList(a, lexer, token, names));
            continue;
        }
        if (std.mem.endsWith(u8, token, "`")) {
            lexer.offset -= token.len;
            var local_names = try names.clone(a);
            defer local_names.deinit(a);
            const parameter = try parsePattern(a, lexer, &local_names, false);
            if (parameter.extractor.pattern.* != .name) return error.InvalidSyntax;
            try result.append(a, .{ .scope = .{
                .arity = 1,
                .parameters = try a.dupe(Pattern, &.{parameter}),
                .instructions = try a.dupe(Instruction, &.{.{ .variable = parameter.extractor.pattern.name }}),
            } });
            continue;
        }
        if (try valueExpression(a, lexer, token, names, 0)) |value| {
            try result.append(a, value);
            continue;
        }
        const definition_dot = if (names.contains(token)) null else std.mem.indexOfScalar(u8, token, '.');
        const definition_name = token[0 .. definition_dot orelse token.len];
        if (names.get(definition_name)) |function| {
            if (function == .scope and function.scope.macro_definition != null) {
                const original = function.scope.macro_definition.?;
                if (definition_dot != null and !sourceHasComponentPlaceholder(original.source)) {
                    reportAt(token, "InvalidComponent: `{s}` cannot take the component `{s}`: the definition of `{s}` has no `.comp` placeholder\n", .{ token, token[definition_dot.?..], definition_name });
                    return error.InvalidComponent;
                }
                const specialized = try a.create(Macro);
                specialized.* = original.*;
                specialized.source = try substituteComponent(a, original.source, if (definition_dot) |dot| token[dot..] else "");
                if (specialized.operands == 0) {
                    var body_lexer: Lexer = .{ .source = specialized.source, .function_name = specialized.name };
                    const body = try sequence(a, &body_lexer, null, false, true, &specialized.names);
                    if (try singleFunction(a, body)) |definition| try result.append(a, definition) else try result.appendSlice(a, body);
                } else {
                    var selected = function;
                    selected.scope.macro_definition = specialized;
                    try result.append(a, selected);
                }
            } else {
                if (definition_dot != null) {
                    reportAt(token, "InvalidComponent: `{s}` cannot take the component `{s}`: `{s}` is not a macro with a `.comp` placeholder\n", .{ token, token[definition_dot.?..], definition_name });
                    return error.InvalidComponent;
                }
                if (isTriadic(function)) {
                    var look = lexer.*;
                    const next = try look.next();
                    if (next == null or !(std.mem.eql(u8, next.?, ",") or std.mem.eql(u8, next.?, "^"))) {
                        std.debug.print("'{s}' is triadic: bind one of its arguments to use it, the first with `{s}^v` or the last with `{s},v`.\n", .{ token, token, token });
                        return error.WrongNumberOfArguments;
                    }
                }
                try result.append(a, function);
            }
            continue;
        }
        if (std.mem.eql(u8, token, "first") or std.mem.eql(u8, token, "last") or std.mem.eql(u8, token, "second") or std.mem.startsWith(u8, token, "first.") or (std.mem.startsWith(u8, token, "last.") and !std.mem.eql(u8, token, "last.row"))) {
            const dot = std.mem.indexOfScalar(u8, token, '.');
            const name = token[0 .. dot orelse token.len];
            const suffix = if (dot) |i| token[i..] else if (std.mem.eql(u8, name, "second")) "" else ".r";
            const index = if (std.mem.eql(u8, name, "first")) "0" else if (std.mem.eql(u8, name, "last")) "-1" else "1";
            try result.appendSlice(a, try parse(a, try std.fmt.allocPrint(a, "select{s},{s}", .{ suffix, index })));
            continue;
        }
        if (std.mem.indexOfScalar(u8, token, '.')) |dot| {
            const name = token[0..dot];
            if (std.mem.eql(u8, name, "Table")) {
                // `Table.x.y` gives each argument its own component; a missing one is scalars.
                var sides: [2]TableSide = .{ .{}, .{} };
                var count: usize = 0;
                var parts = std.mem.splitScalar(u8, token[dot + 1 ..], '.');
                while (parts.next()) |part| : (count += 1) {
                    if (count == 2) return error.InvalidComponent;
                    sides[count] = if (std.mem.eql(u8, part, "r")) .{ .dimensions = 0 } else if (std.mem.eql(u8, part, "vec")) .{ .dimensions = 1 } else if (std.mem.eql(u8, part, "mat")) .{ .dimensions = 2 } else if (std.mem.eql(u8, part, "block")) .{ .dimensions = null, .leading_axes = 1 } else if (std.mem.eql(u8, part, "cell")) .{ .dimensions = null, .leading_axes = 2 } else if (std.mem.eql(u8, part, "whole")) .{ .dimensions = null, .leading_axes = 0 } else return error.InvalidComponent;
                }
                const function = try a.create(Instruction);
                function.* = .{ .primitive = name };
                try result.append(a, .{ .component = .{ .function = function, .dimensions = sides[0].dimensions, .leading_axes = sides[0].leading_axes, .y = sides[1] } });
                continue;
            }
            if (std.mem.eql(u8, name, "keep") or std.mem.eql(u8, name, "inv") or std.mem.eql(u8, name, "equals") or std.mem.eql(u8, name, "join") or std.mem.eql(u8, name, "adjoin") or std.mem.eql(u8, name, "reshape") or std.mem.eql(u8, name, "take") or std.mem.eql(u8, name, "drop") or std.mem.eql(u8, name, "couple") or std.mem.eql(u8, name, "select") or std.mem.eql(u8, name, "indexin") or std.mem.eql(u8, name, "memberof") or std.mem.eql(u8, name, "sort") or std.mem.eql(u8, name, "reverse") or (std.mem.eql(u8, name, "rotate") and !std.mem.eql(u8, token, "rotate.fill")) or std.mem.eql(u8, name, "deduplicate") or std.mem.eql(u8, name, "all_equal") or std.mem.eql(u8, name, "unkeep") or std.mem.eql(u8, name, "uncons") or (std.mem.eql(u8, name, "Unc") or std.mem.eql(u8, name, "Unj") or std.mem.eql(u8, name, "Uny")) or (std.mem.eql(u8, name, "Each") and !std.mem.eql(u8, token, "Each.fill")) or std.mem.eql(u8, name, "Reduce") or std.mem.eql(u8, name, "Accumulate") or std.mem.eql(u8, name, "Transform") or std.mem.eql(u8, name, "Scan") or std.mem.eql(u8, name, "Partials") or std.mem.eql(u8, name, "Find") or std.mem.eql(u8, name, "MapScan") or std.mem.eql(u8, name, "MapFold") or std.mem.eql(u8, name, "Tuples") or std.mem.eql(u8, name, "TuplesWith") or std.mem.eql(u8, name, "Switch") or std.mem.eql(u8, name, "Where")) {
                var parts = std.mem.splitScalar(u8, token[dot + 1 ..], '.');
                var type_dimension: usize = 0;
                var type_shape: []const usize = &.{};
                var axis_dimension: usize = 0;
                var has_type = false;
                var has_axis = false;
                var relative = false;
                var leading_axes: usize = 1;
                var exclusive = false;
                while (parts.next()) |part| {
                    if (std.mem.eql(u8, part, "exclusive")) {
                        if (!std.mem.eql(u8, name, "Scan") or exclusive) return error.InvalidComponent;
                        exclusive = true;
                    } else if (part.len > 0 and (part[0] == 'r' or part[0] == 'c') and (part.len == 1 or std.ascii.isDigit(part[1]))) {
                        if (has_type or has_axis) return error.InvalidComponent;
                        has_type = true;
                        // Each digit adds a fixed dimension; complex scalars add a trailing pair.
                        type_dimension = part.len - 1 + @as(usize, if (part[0] == 'c') 1 else 0);
                        const shape = try a.alloc(usize, type_dimension);
                        for (part[1..], 0..) |digit, i| {
                            if (digit < '0' or digit > '9') return error.InvalidComponent;
                            shape[i] = digit - '0';
                        }
                        if (part[0] == 'c') shape[shape.len - 1] = 2;
                        type_shape = shape;
                    } else if (std.mem.eql(u8, part, "vec") or std.mem.eql(u8, part, "mat")) {
                        if (has_axis) return error.InvalidComponent;
                        has_axis = true;
                        axis_dimension = if (std.mem.eql(u8, part, "vec")) 1 else 2;
                    } else if (std.mem.eql(u8, part, "block") or std.mem.eql(u8, part, "cell")) {
                        if (has_axis) return error.InvalidComponent;
                        has_axis = true;
                        relative = true;
                        leading_axes = if (std.mem.eql(u8, part, "block")) 1 else 2;
                    } else return error.InvalidComponent;
                }
                const function = try a.create(Instruction);
                function.* = .{ .primitive = if (exclusive) "Scan.exclusive" else name };
                if (!has_type and !has_axis and exclusive) {
                    try result.append(a, function.*);
                    continue;
                }
                try result.append(a, .{ .component = .{ .function = function, .dimensions = if (relative) null else type_dimension + axis_dimension, .leading_axes = leading_axes, .type_shape = type_shape } });
                continue;
            }
        }
        if (try strand(a, lexer, token, names)) |value| {
            try result.append(a, .{ .literal = value });
        } else {
            if (!@import("primitives.zig").known(token)) {
                std.debug.print("Unknown primitive: {s}\n", .{token});
                return error.UnknownPrimitive;
            }
            try result.append(a, .{ .primitive = token });
        }
    }
    if (close != null and !implicit) return error.InvalidSyntax;
    if (result.items.len > 0 and result.items[result.items.len - 1] == .combinator) {
        if (spans.items.len == result.items.len) {
            const span = spans.items[spans.items.len - 1];
            reportAt(span, "ExpectedFunction: `{s}` has no function to its right\n", .{std.mem.trim(u8, span, " \t\r\n")});
            expected_function_reported = true;
        }
        return error.ExpectedFunction;
    }
    return bindFunctions(a, result.items, !root, spans.items, argument_list);
}

/// Give the items appended to `result` since the last call the source consumed since then.
fn syncSpans(a: std.mem.Allocator, spans: *std.ArrayList([]const u8), len: usize, source: []const u8, start: *usize, end: usize) !void {
    if (spans.items.len > len) spans.shrinkRetainingCapacity(len);
    while (spans.items.len < len) try spans.append(a, source[start.*..end]);
    start.* = end;
}

/// The source text from the start of `first` to the end of `last`, which are spans of one source.
fn joinSpans(first: []const u8, last: []const u8) []const u8 {
    const length = @intFromPtr(last.ptr) + last.len - @intFromPtr(first.ptr);
    return std.mem.trim(u8, first.ptr[0..length], " \t\r\n");
}
// `[{a b c}]`, or `⟦a b c⟧`, holds the arguments of a HOF that takes three or more:
// `Fanout [{f g h}]`, `Recurse [{base children combine}]`, `Match [{"f1" g1 "f2" g2}]`.
// Each item is one function or value; a combination of functions needs its own scope: `[{sum (sort first)}]`.
// An item may itself be a list, which only `Fanout` accepts: `Fanout [{[{f g}] [{h k}]}]` fans out to a matrix.
fn argumentList(a: std.mem.Allocator, lexer: *Lexer, open: []const u8, names: *const std.StringHashMapUnmanaged(Instruction)) anyerror!Instruction {
    const unicode = std.mem.eql(u8, open, "⟦");
    if (!unicode) _ = try lexer.next();
    lexer.argument_list = true;
    const items = try sequence(a, lexer, if (unicode) "⟧" else "}", false, false, names);
    if (!unicode) {
        const close = (try lexer.next()) orelse return error.InvalidSyntax;
        if (!std.mem.eql(u8, close, "]")) return error.InvalidSyntax;
    }
    if (items.len == 0) return error.ExpectedFunction;
    return .{ .arguments = items };
}

/// Pop the `[{...}]` argument list that follows the HOF `name`.
fn popArguments(result: *std.ArrayList(Instruction), name: []const u8) ![]const Instruction {
    const operand = result.pop() orelse return error.ExpectedFunction;
    if (operand != .arguments) {
        std.debug.print("`{s}` takes its arguments in brackets: `{s} [{{...}}]`.\n", .{ name, name });
        return error.ExpectedFunction;
    }
    return operand.arguments;
}

/// Check that a function in a `[{...}]` argument list has the given arity.
fn requireListArity(function: Instruction, name: []const u8, arity: usize) !void {
    if (isValue(function) or function == .combinator or function == .arguments) {
        std.debug.print("`{s} [{{...}}]` expected a function; write a combination of functions as a scope: `[{{f (g h)}}]`.\n", .{name});
        return error.ExpectedFunction;
    }
    if (@import("runtime.zig").functionArity(function) != arity) {
        std.debug.print("`{s} [{{...}}]` expected a {s} function, but ", .{ name, if (arity == 1) "monadic" else "dyadic" });
        printArityInstruction(function);
        std.debug.print(" is not.\n", .{});
        return error.WrongNumberOfArguments;
    }
    if (function == .scope) try validateNestedScope(function);
}

// A scope with parameters was validated when parsed: its body is a value expression,
// or, when curried, a function of fewer arguments than the scope takes.
fn validateNestedScope(instruction: Instruction) anyerror!void {
    if (instruction.scope.parameters.len != 0) return;
    try validateCombinatorArity(instruction.scope.instructions, instruction.scope.arity);
}

// Place a prefix combinator after the first bound function of each branch.
fn insertPrefixCombinator(a: std.mem.Allocator, body: []const Instruction, kind: Combinator) anyerror![]const Instruction {
    if (body.len == 1 and body[0] == .superposition) {
        var superposition = body[0];
        const branches = try a.alloc([]const Instruction, superposition.superposition.branches.len);
        for (branches, superposition.superposition.branches) |*branch, original| branch.* = try insertPrefixCombinator(a, original, kind);
        superposition.superposition.branches = branches;
        return a.dupe(Instruction, &.{superposition});
    }
    if (body.len < 2) return error.ExpectedFunction;
    const result = try a.alloc(Instruction, body.len + 1);
    result[0] = body[0];
    result[1] = .{ .combinator = .{ .kind = kind } };
    @memcpy(result[2..], body[1..]);
    return result;
}

fn printArityInstruction(instruction: Instruction) void {
    switch (instruction) {
        .primitive, .variable => |name| std.debug.print("{s}", .{displayName(name)}),
        .partial => |partial| std.debug.print("{s} (partially applied)", .{partial.name}),
        .component => |component| printArityInstruction(component.function.*),
        .scope => |scope| {
            if (scope.name) |name| return std.debug.print("{s}", .{name});
            std.debug.print("(", .{});
            for (scope.instructions, 0..) |child, i| {
                if (i > 0) std.debug.print(" ", .{});
                printArityInstruction(child);
            }
            std.debug.print(")", .{});
        },
        .combinator => |combinator| std.debug.print("{s}|{s}", .{ if (combinator.yeild) "~> " else "", @tagName(combinator.kind) }),
        else => std.debug.print("{s}", .{@tagName(instruction)}),
    }
}

// Arity pattern of an explicit combinator, as in the README table: the
// function before it, then each function operand after it.
fn combinatorArities(kind: Combinator) []const usize {
    return switch (kind) {
        .s, .sig, .d, .delta, .psi => &.{ 1, 2 },
        .n, .nu => &.{ 2, 2 },
        .phi, .d2 => &.{ 1, 1, 2 },
        .x => &.{ 1, 2, 2 },
        .chi => &.{ 2, 1, 2 },
        .phi1 => &.{ 2, 2, 2 },
        .b, .w, .c => &.{},
    };
}

/// Validate a scope's body, showing the scope's source line when its arity is wrong.
fn validateScopeArity(body: []const Instruction, declared: usize, span: []const u8) !void {
    validateCombinatorArity(body, declared) catch |err| {
        if (err == error.WrongNumberOfArguments) reportAt(span, "", .{});
        return err;
    };
}

// Composition preserves the input arity; the other combinators declare it.
fn validateCombinatorArity(body: []const Instruction, declared: usize) !void {
    // A leading monadic combinator makes a function of the dyadic body after it.
    if (body.len > 0 and body[0] == .combinator and isMonadicCombinator(body[0].combinator.kind)) {
        const kind = body[0].combinator.kind;
        const arity: usize = if (kind == .w) 1 else 2;
        if (arity != declared) {
            std.debug.print("WrongNumberOfArguments: combinator {s} makes a function of {d} argument(s), but its scope declares {d}.\n", .{ @tagName(kind), arity, declared });
            return error.WrongNumberOfArguments;
        }
        return validateCombinatorArity(body[1..], 2);
    }
    // A dyadic body composes with b₁, which needs a dyadic first function. A monadic
    // first function would start a b chain and silently discard the second argument,
    // unless a combinator taking a monadic first function (|d, |delta, |psi, ...) follows it.
    if (declared == 2 and body.len > 0 and body[0] != .combinator and
        @import("runtime.zig").functionArity(body[0]) == 1)
    {
        const first_combinator: ?Combinator = for (body) |instruction| {
            if (instruction == .combinator) break instruction.combinator.kind;
        } else null;
        if (first_combinator == null or first_combinator.? == .b) {
            std.debug.print("WrongNumberOfArguments: a dyadic function cannot start with the monadic function ", .{});
            printArityInstruction(body[0]);
            std.debug.print(": it would discard the second argument.\n  Composition in a dyadic scope is b₁, whose first function is dyadic; b is monadic.\n  To transform one argument use |delta (x), |d (y) or |psi (both), e.g. `f |d g` is x y -> g(x, f(y)).\n", .{});
            return error.WrongNumberOfArguments;
        }
    }
    // Ordinary composition passes one result onward (B/B1). Only an
    // explicit combinator may supply two arguments to a later function.
    var available = declared;
    var explicit_operands: usize = 0;
    var active_combinator: []const u8 = "b";
    var argument_source: ?Instruction = null;
    // Arity of the leading function chain, before any explicit combinator.
    var prefix_arity: ?usize = null;
    var seen_combinator = false;
    for (body, 0..) |instruction, index| {
        if (instruction == .combinator) {
            if (instruction.combinator.yeild and explicit_operands != 0) return error.ExpectedFunction;
            // Check the whole arity pattern: the function before the combinator
            // (the composed prefix) and each function operand after it.
            const kind = instruction.combinator.kind;
            const expected = combinatorArities(kind);
            if (expected.len > 0) {
                var got: [3]?usize = .{ null, null, null };
                got[0] = if (seen_combinator) declared else prefix_arity;
                for (1..expected.len) |i| {
                    if (index + i < body.len) got[i] = @import("runtime.zig").functionArity(body[index + i]);
                }
                var mismatch = false;
                for (expected, 0..) |arity, i| if (got[i]) |actual| if (actual != arity) {
                    mismatch = true;
                };
                if (mismatch) {
                    std.debug.print("WrongNumberOfArguments: |{s} expects arities [", .{@tagName(kind)});
                    for (expected, 0..) |arity, i| std.debug.print("{s}{d}", .{ if (i > 0) " " else "", arity });
                    std.debug.print("] got arities [", .{});
                    for (got[0..expected.len], 0..) |arity, i| {
                        if (i > 0) std.debug.print(" ", .{});
                        if (arity) |n| std.debug.print("{d}", .{n}) else std.debug.print("?", .{});
                    }
                    std.debug.print("]\n", .{});
                    const counterpart: ?[]const u8 = switch (kind) {
                        .d2 => "chi",
                        .chi => "d2",
                        .x => "phi1",
                        .phi1 => "x",
                        else => null,
                    };
                    if (counterpart) |name| if (got[0] != null and got[0].? != expected[0]) std.debug.print("  Use |{s} for a {s} first function.\n", .{ name, if (got[0].? == 1) "monadic" else "dyadic" });
                    return error.WrongNumberOfArguments;
                }
            }
            seen_combinator = true;
            argument_source = null;
            active_combinator = @tagName(instruction.combinator.kind);
            explicit_operands = switch (instruction.combinator.kind) {
                .b => 0,
                .d2, .phi1, .phi, .x, .chi => 2,
                else => 1,
            };
            available = if (instruction.combinator.kind == .b) 1 else 2;
            continue;
        }
        if (index == 0) prefix_arity = @import("runtime.zig").functionArity(instruction);
        if (instruction == .scope) try validateNestedScope(instruction);
        // A literal pipeline supplies its own arguments, independent of this scope.
        const self_supplied = instruction == .scope and instruction.scope.default_arguments != null;
        if (explicit_operands > 0 and available == 2) {
            explicit_operands -= 1;
        } else if (if (self_supplied) null else @import("runtime.zig").functionArity(instruction)) |arity| {
            if (arity > available) {
                if (argument_source) |source| {
                    std.debug.print("WrongNumberOfArguments: incompatible function operands for composition.\n  Function: B combinator (|b)\n  Arguments: ", .{});
                    printArityInstruction(source);
                    std.debug.print(", ", .{});
                    printArityInstruction(instruction);
                    std.debug.print("\n  ", .{});
                    printArityInstruction(instruction);
                    std.debug.print(" expects {d} value argument(s), but composition passes one result from ", .{arity});
                    printArityInstruction(source);
                    std.debug.print(".\n", .{});
                } else {
                    std.debug.print("WrongNumberOfArguments: function requires more value arguments than |{s} supplies.\n  Function: ", .{active_combinator});
                    printArityInstruction(instruction);
                    std.debug.print("\n  Expected: {d} value argument(s); supplied: {d} from the enclosing function or combinator.\n", .{ arity, available });
                }
                std.debug.print("  Argument values, types, and shapes are unknown during parsing.\n", .{});
                return error.WrongNumberOfArguments;
            }
        }
        if (explicit_operands == 0) {
            available = 1;
            active_combinator = "b";
            argument_source = instruction;
        }
    }
    var result_arity: ?usize = null;
    var combinator_name: []const u8 = "";
    var first_combinator = true;
    for (body) |instruction| {
        if (instruction == .superposition) {
            for (instruction.superposition.branches) |branch| try validateCombinatorArity(branch, declared);
        }
        if (instruction != .combinator) continue;
        switch (instruction.combinator.kind) {
            .s, .sig, .phi => {
                result_arity = 1;
                combinator_name = @tagName(instruction.combinator.kind);
            },
            .n, .nu, .d, .delta, .psi, .d2, .phi1, .x, .chi => {
                result_arity = 2;
                combinator_name = @tagName(instruction.combinator.kind);
            },
            // A leading |b makes a monadic function; after another combinator it continues that combinator's chain.
            .b => if (first_combinator) {
                result_arity = 1;
                combinator_name = "b";
            },
            .w, .c => return error.InvalidSyntax,
        }
        first_combinator = false;
    }
    if (result_arity) |arity| if (arity != declared) {
        std.debug.print("WrongNumberOfArguments: combinator |{s} makes a function of {d} argument(s), but its scope declares {d}.\n  () and \\ declare monadic scopes, {{}} and \\\\ dyadic ones.\n", .{ combinator_name, arity, declared });
        return error.WrongNumberOfArguments;
    };
}

// Fold from the right after partial applications have been parsed.
fn bindFunctions(a: std.mem.Allocator, input: []const Instruction, lift_scopes: bool, input_spans: ?[]const []const u8, argument_list: bool) anyerror![]const Instruction {
    var binding: ?[]const u8 = null;
    return bindFunctionsReporting(a, input, lift_scopes, input_spans, argument_list, &binding) catch |err| {
        if (err == error.ExpectedFunction and !expected_function_reported) {
            expected_function_reported = true;
            if (binding) |span| {
                reportAt(span, "ExpectedFunction: `{s}` is missing a function operand\n", .{std.mem.trim(u8, span, " \t\r\n")});
            } else std.debug.print("ExpectedFunction\n", .{});
        }
        return err;
    };
}

/// `binding` holds the source of the item being bound, for error messages.
/// `argument_list`: `input` is the items of a `[{...}]` list, which may themselves be lists.
fn bindFunctionsReporting(a: std.mem.Allocator, input: []const Instruction, lift_scopes: bool, input_spans: ?[]const []const u8, argument_list: bool, binding: *?[]const u8) anyerror![]const Instruction {
    // Lift grouped function alternatives so subsequent functions compose with
    // each branch. Keep the outermost scope as the program arity declaration.
    var prepared: std.ArrayList(Instruction) = .empty;
    for (input) |original| {
        var instruction = original;
        if (lift_scopes and instruction == .scope) {
            const body = instruction.scope.instructions;
            if (body.len == 1 and body[0] == .superposition and body[0].superposition.function_alternatives) {
                const alternatives = try a.alloc(Instruction, body[0].superposition.branches.len);
                for (alternatives, body[0].superposition.branches) |*choice, branch| {
                    choice.* = instruction;
                    choice.scope.instructions = branch;
                }
                instruction = .{ .function_choices = alternatives };
            }
        }
        try prepared.append(a, instruction);
    }
    var expanded: std.ArrayList(Instruction) = .empty;
    var cursor: usize = 0;
    while (cursor < prepared.items.len) {
        var instruction = prepared.items[cursor];
        cursor += 1;
        if (instruction == .alternative) return error.ExpectedFunction;
        if (cursor < prepared.items.len and prepared.items[cursor] == .alternative) {
            var choices: std.ArrayList(Instruction) = .empty;
            if (instruction == .literal or instruction == .combinator) return error.ExpectedFunction;
            if (instruction == .function_choices) try choices.appendSlice(a, instruction.function_choices) else try choices.append(a, instruction);
            while (cursor < prepared.items.len and prepared.items[cursor] == .alternative) {
                cursor += 1;
                if (cursor == prepared.items.len) return error.ExpectedFunction;
                const next = prepared.items[cursor];
                cursor += 1;
                if (next == .literal or next == .combinator or next == .alternative) return error.ExpectedFunction;
                if (next == .function_choices) try choices.appendSlice(a, next.function_choices) else try choices.append(a, next);
            }
            instruction = .{ .function_choices = try choices.toOwnedSlice(a) };
        }
        try expanded.append(a, instruction);
    }
    const instructions = expanded.items;
    // Merging function alternatives shifts the items, so their spans no longer line up.
    const spans = if (input_spans) |s| (if (s.len == instructions.len) s else null) else null;
    var dimensions: std.ArrayList(usize) = .empty;
    var count: usize = 1;
    var function_alternatives = false;
    for (instructions) |instruction| {
        if (instruction == .function_choices) function_alternatives = true;
        if (instruction == .choices or instruction == .function_choices) {
            const choices = if (instruction == .choices) instruction.choices else instruction.function_choices;
            try dimensions.append(a, choices.len);
            count = try std.math.mul(usize, count, choices.len);
        }
    }
    if (dimensions.items.len > 0) {
        const branches = try a.alloc([]const Instruction, count);
        for (branches, 0..) |*branch, index| {
            const selected = try a.dupe(Instruction, instructions);
            var remaining = index;
            // Function alternatives follow source order; literal-only products
            // retain their existing first-choice-fastest ordering.
            var stride = count;
            for (selected) |*instruction| {
                if (instruction.* == .choices or instruction.* == .function_choices) {
                    const choices = if (instruction.* == .choices) instruction.choices else instruction.function_choices;
                    if (function_alternatives) {
                        stride /= choices.len;
                        instruction.* = choices[(index / stride) % choices.len];
                    } else {
                        instruction.* = choices[remaining % choices.len];
                        remaining /= choices.len;
                    }
                }
            }
            branch.* = try bindFunctions(a, selected, false, spans, false);
        }
        if (!function_alternatives) std.mem.reverse(usize, dimensions.items);
        return a.dupe(Instruction, &.{.{ .superposition = .{ .branches = branches, .shape = try dimensions.toOwnedSlice(a), .function_alternatives = function_alternatives } }});
    }
    var result: std.ArrayList(Instruction) = .empty;
    // starts[k] is the index of the leftmost instruction that result.items[k] was bound from.
    var starts: std.ArrayList(usize) = .empty;
    var i = instructions.len;
    while (i > 0) : ({
        if (starts.items.len > result.items.len) starts.shrinkRetainingCapacity(result.items.len);
        while (starts.items.len < result.items.len) try starts.append(a, i);
    }) {
        i -= 1;
        binding.* = if (spans) |s| s[i] else null;
        var instruction = instructions[i];
        if (instruction == .scope and instruction.scope.macro_definition != null) {
            const macro = instruction.scope.macro_definition.?;
            var local_names = try macro.names.clone(a);
            defer local_names.deinit(a);
            const placeholder_names = [_][3][]const u8{ .{ "_f", "_f1", "_f2" }, .{ "_g", "_g1", "_g2" } };
            for (placeholder_names[0..macro.operands], macro.arities[0..macro.operands], 0..) |spellings, required, index| {
                const operand = result.pop() orelse return error.ExpectedFunction;
                if (isValue(operand) or operand == .combinator or operand == .alternative) return error.ExpectedFunction;
                if (required != 0) if (@import("runtime.zig").functionArity(operand)) |arity| if (arity != required) {
                    std.debug.print("'{s}' takes a {s} function as its {s} operand, but was given a {s} one.\n", .{ macro.name, arityWord(required), if (index == 0) "first" else "second", arityWord(arity) });
                    return error.WrongNumberOfArguments;
                };
                for (spellings) |placeholder| {
                    try local_names.put(a, placeholder, operand);
                    try local_names.put(a, fmt.unicodeLambdaName(placeholder).?, operand);
                }
            }
            var body_lexer: Lexer = .{ .source = macro.source, .function_name = macro.name };
            const body = try sequence(a, &body_lexer, null, false, true, &local_names);
            // `Pairwise = Lambda Stencil,2 _f` is a single function; a combination needs a scope: `Lambda\ ...`.
            instruction = if (body.len == 1 and body[0] == .scope and body[0].scope.macro_definition == null) body[0] else (try singleFunction(a, body)) orelse return error.InvalidSyntax;
            if (macro.argument) |argument| {
                if (@import("runtime.zig").functionArity(instruction) != 2) {
                    std.debug.print("'{s},...' binds the second argument of the function '{s}' makes, but that function is not dyadic.\n", .{ macro.name, macro.name });
                    return error.WrongNumberOfArguments;
                }
                const function = try a.create(Instruction);
                function.* = instruction;
                if (argument == .literal) {
                    instruction = .{ .applied = .{ .function = function, .argument = argument.literal } };
                } else {
                    const bound = try a.create(Instruction);
                    bound.* = argument;
                    instruction = .{ .dynamic_applied = .{ .function = function, .argument = bound } };
                }
            }
        }
        var component = if (instruction == .component) instruction.component else null;
        if (component) |c| instruction = c.function.*;
        // `F,v` binds a HOF's last argument and `F^v` its first: both are parsed as `F,v`,
        // and the result of `F^v` is flipped before the argument is applied.
        const dynamic_first = instruction == .dynamic_applied and instruction.dynamic_applied.function.* == .flip and instruction.dynamic_applied.function.flip.* == .primitive;
        const dynamic = if (instruction == .dynamic_applied and (instruction.dynamic_applied.function.* == .primitive or dynamic_first)) instruction.dynamic_applied else null;
        if (dynamic) |application| instruction = .{ .partial = .{ .name = if (dynamic_first) application.function.flip.primitive else application.function.primitive, .argument = .{ .data = &.{0} } } };
        const name = switch (instruction) {
            .primitive => |name| name,
            .partial => |partial| partial.name,
            else => "",
        };
        if (std.mem.eql(u8, name, "InnerProduct")) {
            const reduce = result.pop() orelse return error.ExpectedFunction;
            const combine = result.pop() orelse return error.ExpectedFunction;
            if (reduce != .primitive or combine != .primitive) return error.ExpectedFunction;
            const product_name = try std.fmt.allocPrint(a, "InnerProduct.{s}.{s}", .{ reduce.primitive, combine.primitive });
            if (@import("builtins/products.zig").lookup(product_name) == null) return error.ExpectedMonoid;
            try result.append(a, if (instruction == .partial)
                .{ .partial = .{ .name = product_name, .argument = instruction.partial.argument } }
            else
                .{ .primitive = product_name });
        } else if (std.mem.eql(u8, name, "ApplyUnder")) {
            const function = result.pop() orelse return error.ExpectedFunction;
            const transform = result.pop() orelse return error.ExpectedFunction;
            // Like uiua, a constant-bound dyadic is undone by its inverse bound to the same constant.
            const primitives = @import("primitives.zig");
            const inverse: Instruction = switch (transform) {
                .primitive => |primitive| .{ .primitive = primitives.inverses.get(primitive) orelse return error.NoInverse },
                .partial => |partial| if (std.mem.eql(u8, partial.name, "transpose")) blk: {
                    // `transpose,p` is undone by `transpose` bound to the inverse permutation of `p`.
                    const axes = @import("builtins/axis_polymorphic.zig").permutationAxes(a, partial.argument) catch return error.NoInverse;
                    const data = try a.alloc(f64, axes.len);
                    for (axes, 0..) |axis, position| data[axis] = @floatFromInt(position);
                    const shape = try a.dupe(usize, &.{axes.len});
                    break :blk .{ .partial = .{ .name = "transpose", .argument = .{ .data = data, .shape = shape } } };
                } else if (primitives.partial_inverses.get(partial.name)) |inverse_name|
                    .{ .partial = .{ .name = inverse_name, .argument = partial.argument } }
                else if (primitives.anti_inverses.get(partial.name)) |inverse_name| blk: {
                    // An anti inverse binds the constant to the other argument: `log,b` is undone by `Flip,b power`.
                    const inverse_function = try a.create(Instruction);
                    inverse_function.* = .{ .primitive = inverse_name };
                    const flipped = try a.create(Instruction);
                    flipped.* = .{ .flip = inverse_function };
                    break :blk .{ .applied = .{ .function = flipped, .argument = partial.argument } };
                } else return error.NoInverse,
                .applied => |applied| blk: {
                    // `Flip,b power` is undone by `log,b`.
                    if (applied.function.* != .flip or applied.function.flip.* != .primitive) return error.NoInverse;
                    const flipped_name = applied.function.flip.primitive;
                    for (primitives.anti_inverses.keys(), primitives.anti_inverses.values()) |inverse_name, anti_name| {
                        if (std.mem.eql(u8, anti_name, flipped_name)) break :blk .{ .partial = .{ .name = inverse_name, .argument = applied.argument } };
                    }
                    return error.NoInverse;
                },
                else => return error.NoInverse,
            };
            const arity = @import("runtime.zig").functionArity(function) orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(transform) != 1 or (arity != 1 and arity != 2)) return error.WrongNumberOfArguments;
            if (instruction == .partial and arity != 2) return error.WrongNumberOfArguments;
            const transform_ptr = try a.create(Instruction);
            transform_ptr.* = transform;
            const function_ptr = try a.create(Instruction);
            function_ptr.* = function;
            const inverse_ptr = try a.create(Instruction);
            inverse_ptr.* = inverse;
            var bound: Instruction = .{ .under = .{ .transform = transform_ptr, .function = function_ptr, .inverse = inverse_ptr } };
            if (instruction == .partial) {
                const under = try a.create(Instruction);
                under.* = bound;
                bound = .{ .applied = .{ .function = under, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Switchuiua")) {
            const no = result.pop() orelse return error.ExpectedFunction;
            const yes = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(yes) != 1 or @import("runtime.zig").functionArity(no) != 1) return error.WrongNumberOfArguments;
            const yes_ptr = try a.create(Instruction);
            yes_ptr.* = yes;
            const no_ptr = try a.create(Instruction);
            no_ptr.* = no;
            var bound: Instruction = .{ .switch_fn = .{ .yes = yes_ptr, .no = no_ptr } };
            if (instruction == .partial) {
                const function = try a.create(Instruction);
                function.* = bound;
                bound = .{ .applied = .{ .function = function, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Join")) {
            if (instruction == .partial) return error.WrongNumberOfArguments;
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(operand) != 2) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .join = function });
        } else if (std.mem.eql(u8, name, "Flip")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(operand) != 2) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            const bound: Instruction = .{ .flip = function };
            if (instruction == .partial) {
                const flipped = try a.create(Instruction);
                flipped.* = bound;
                try result.append(a, .{ .applied = .{ .function = flipped, .argument = instruction.partial.argument } });
            } else try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Focus")) {
            // `Focus,i f` applies f to the part of its argument that `pick,i` selects.
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(operand) != 1) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            const bound: Instruction = .{ .focus = function };
            if (instruction == .partial) {
                const focused = try a.create(Instruction);
                focused.* = bound;
                try result.append(a, .{ .applied = .{ .function = focused, .argument = instruction.partial.argument } });
            } else try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Diskcache")) {
            if (instruction == .partial) return error.WrongNumberOfArguments;
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (isValue(operand) or operand == .combinator) return error.ExpectedFunction;
            _ = @import("runtime.zig").functionArity(operand) orelse return error.ExpectedFunction;
            // The operand was bound from the instructions after `Diskcache` up to the next unconsumed one.
            const s = spans orelse {
                std.debug.print("Diskcache cannot find the source of its function here; give it a scope: `Diskcache (...)`.\n", .{});
                return error.InvalidSyntax;
            };
            const last = if (result.items.len > 0) starts.items[result.items.len - 1] - 1 else instructions.len - 1;
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .diskcache = .{ .function = function, .code = try a.dupe(u8, joinSpans(s[i + 1], s[last])) } });
        } else if (std.mem.eql(u8, name, "Assert")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (instruction == .partial or @import("runtime.zig").functionArity(operand) != 1) {
                std.debug.print("`Assert f` takes a monadic function.\n", .{});
                return error.WrongNumberOfArguments;
            }
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .assert = function });
        } else if (@import("primitives.zig").dumpFormat(name)) |format| {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (instruction == .partial or @import("runtime.zig").functionArity(operand) != 1) {
                std.debug.print("`Dump f` takes a monadic function.\n", .{});
                return error.WrongNumberOfArguments;
            }
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .dump = .{ .function = function, .format = format } });
        } else if (@import("primitives.zig").debugFormats(name)) |formats| {
            const operand = result.pop() orelse return error.ExpectedFunction;
            const arity = @import("runtime.zig").functionArity(operand) orelse return error.ExpectedFunction;
            if (instruction == .partial and arity != 2) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            var bound: Instruction = .{ .debug = .{ .function = function, .x = formats.x, .y = formats.y, .o = formats.o } };
            if (instruction == .partial) {
                const logged = try a.create(Instruction);
                logged.* = bound;
                bound = .{ .applied = .{ .function = logged, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Print")) {
            if (instruction != .partial) {
                std.debug.print("`Print` takes its message with a comma: `Print,\"message\" f`.\n", .{});
                return error.WrongNumberOfArguments;
            }
            const operand = result.pop() orelse return error.ExpectedFunction;
            _ = @import("runtime.zig").functionArity(operand) orelse return error.ExpectedFunction;
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .print = .{ .function = function, .message = instruction.partial.argument } });
        } else if (std.mem.eql(u8, name, "Unc") or std.mem.eql(u8, name, "Unj") or std.mem.eql(u8, name, "Uny")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (operand == .combinator or operand == .literal) return error.ExpectedFunction;
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, if (std.mem.eql(u8, name, "Uny")) .{ .uny = function } else if (std.mem.eql(u8, name, "Unj")) .{ .unj = function } else .{ .unc = function });
        } else if (std.mem.eql(u8, name, "Find")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(operand) != 1) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .find = function });
        } else if (std.mem.eql(u8, name, "Recurse") or std.mem.eql(u8, name, "Recurse1")) {
            const functions = try popArguments(&result, name);
            if (functions.len != 3) {
                std.debug.print("`{s} [{{base children combine}}]` takes three functions, not {d}.\n", .{ name, functions.len });
                return error.WrongNumberOfArguments;
            }
            for (functions, 0..) |function, operand_index| {
                const arity = @import("runtime.zig").functionArity(function) orelse 0;
                try requireListArity(function, name, if (operand_index == 2 and arity == 2) 2 else 1);
            }
            try result.append(a, .{ .recurse = .{ .base = &functions[0], .children = &functions[1], .combine = &functions[2], .child_indices = std.mem.eql(u8, name, "Recurse1") } });
        } else if (std.mem.eql(u8, name, "Switch")) {
            const functions = try popArguments(&result, name);
            if (functions.len < 2) {
                std.debug.print("`Switch [{{makeindex f0 f1 ...}}]` takes an index function and at least one branch.\n", .{});
                return error.WrongNumberOfArguments;
            }
            const arity = @import("runtime.zig").functionArity(functions[0]) orelse 1;
            if (arity != 1 and arity != 2) return error.WrongNumberOfArguments;
            for (functions) |function| try requireListArity(function, name, arity);
            try result.append(a, .{ .switch_list = .{ .index = &functions[0], .branches = functions[1..], .arity = arity } });
        } else if (std.mem.eql(u8, name, "Where")) {
            const functions = try popArguments(&result, name);
            if (functions.len < 2) {
                std.debug.print("`Where [{{makeindex f0 f1 ...}}]` takes an index function and at least one branch.\n", .{});
                return error.WrongNumberOfArguments;
            }
            const arity = @import("runtime.zig").functionArity(functions[0]) orelse 1;
            if (arity != 1 and arity != 2) return error.WrongNumberOfArguments;
            for (functions) |function| try requireListArity(function, name, arity);
            try result.append(a, .{ .where = .{ .index = &functions[0], .branches = functions[1..], .arity = arity } });
        } else if (std.mem.eql(u8, name, "Piecewise")) {
            const functions = try popArguments(&result, name);
            if (functions.len < 1) {
                std.debug.print("`Piecewise [{{f0 f1 ...}}]` takes at least one function.\n", .{});
                return error.WrongNumberOfArguments;
            }
            for (functions) |function| try requireListArity(function, name, 1);
            var bound: Instruction = .{ .piecewise = functions };
            if (instruction == .partial) {
                const function = try a.create(Instruction);
                function.* = bound;
                bound = .{ .applied = .{ .function = function, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Fanout")) {
            const items = try popArguments(&result, name);
            // A nested list is a row: `Fanout [{[{f g}] [{h k}]}]` is `Fanout [{(Fanout [{f g}]) (Fanout [{h k}])}]`.
            const functions = try a.alloc(Instruction, items.len);
            for (functions, items) |*function, item| {
                function.* = if (item == .arguments) .{ .fanout = item.arguments } else item;
                for (if (item == .arguments) item.arguments else &.{item}) |f| try requireListArity(f, name, 1);
            }
            try result.append(a, .{ .fanout = functions });
        } else if (std.mem.eql(u8, name, "Match")) {
            const items = try popArguments(&result, name);
            if (items.len % 2 != 0) {
                std.debug.print("`Match [{{\"f1\" g1 \"f2\" g2 ...}}]` takes pairs of a format string and a function.\n", .{});
                return error.WrongNumberOfArguments;
            }
            const patterns = try a.alloc(@import("runtime.zig").Value, items.len / 2);
            const functions = try a.alloc(Instruction, items.len / 2);
            for (patterns, functions, 0..) |*pattern, *function, pair| {
                const folded = try foldValue(a, items[2 * pair]);
                if (folded != .literal or folded.literal.tuple != null or folded.literal.shape.len > 1) {
                    std.debug.print("`Match [{{...}}]` expected a format string at position {d}.\n", .{2 * pair + 1});
                    return error.ExpectedLiteral;
                }
                pattern.* = folded.literal;
                try requireListArity(items[2 * pair + 1], name, 1);
                function.* = items[2 * pair + 1];
            }
            try result.append(a, .{ .match = .{ .patterns = patterns, .functions = functions } });
        } else if (std.mem.eql(u8, name, "MapScan") or std.mem.eql(u8, name, "MapFold")) {
            const operation = result.pop() orelse return error.ExpectedFunction;
            const mapper = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(mapper) != 1 or @import("runtime.zig").functionArity(operation) != 2) return error.WrongNumberOfArguments;
            const identity = @import("builtins/hofs.zig").monoidIdentity(&operation) orelse return error.ExpectedMonoid;
            const function = try a.create(Instruction);
            function.* = .{ .scope = .{ .arity = 2, .instructions = try a.dupe(Instruction, &.{ mapper, .{ .combinator = .{ .kind = .d } }, operation }) } };
            try result.append(a, if (std.mem.eql(u8, name, "MapFold"))
                .{ .map_fold = .{ .function = function, .identity = identity } }
            else
                .{ .map_scan = .{ .function = function, .identity = identity } });
        } else if (std.mem.eql(u8, name, "Paths") or std.mem.eql(u8, name, "Path")) {
            const functions = try popArguments(&result, name);
            if (functions.len != 2 and functions.len != 3) {
                std.debug.print("`{s} [{{neighbors goal}}]` or `{s} [{{neighbors goal heuristic}}]` takes two or three functions, not {d}.\n", .{ name, name, functions.len });
                return error.WrongNumberOfArguments;
            }
            var dyadic = false;
            for (functions) |function| {
                const arity = @import("runtime.zig").functionArity(function) orelse 1;
                if (arity != 1 and arity != 2) return error.WrongNumberOfArguments;
                try requireListArity(function, name, arity);
                dyadic = dyadic or arity == 2;
            }
            var bound: Instruction = .{ .shortest_path = .{
                .neighbors = &functions[0],
                .goal = &functions[1],
                .heuristic = if (functions.len == 3) &functions[2] else null,
                .first = std.mem.eql(u8, name, "Path"),
            } };
            if (instruction == .partial) {
                if (!dyadic) return error.WrongNumberOfArguments;
                const function = try a.create(Instruction);
                function.* = bound;
                bound = .{ .applied = .{ .function = function, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "MapAccum") or std.mem.eql(u8, name, "Mapaccum")) {
            const map = result.pop() orelse return error.ExpectedFunction;
            const update_ptr = if (std.mem.eql(u8, name, "MapAccum")) blk: {
                const update = result.pop() orelse return error.ExpectedFunction;
                if (@import("runtime.zig").functionArity(update) != 2) return error.WrongNumberOfArguments;
                const ptr = try a.create(Instruction);
                ptr.* = update;
                break :blk ptr;
            } else null;
            if (@import("runtime.zig").functionArity(map) != 2) return error.WrongNumberOfArguments;
            const map_ptr = try a.create(Instruction);
            map_ptr.* = map;
            var bound: Instruction = .{ .map_accum = .{ .map = map_ptr, .update = update_ptr } };
            if (instruction == .partial) {
                const function = try a.create(Instruction);
                function.* = bound;
                bound = .{ .applied = .{ .function = function, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else if (std.mem.eql(u8, name, "Repeat") or std.mem.eql(u8, name, "Repeat.check")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            const arity = @import("runtime.zig").functionArity(operand) orelse return error.ExpectedFunction;
            const first = try a.create(Instruction);
            first.* = operand;
            var second: ?*const Instruction = null;
            if (arity == 2 and instruction == .partial and
                result.items.len > 0 and @import("runtime.zig").functionArity(result.items[result.items.len - 1]) == 2)
            {
                const other = result.pop().?;
                const ptr = try a.create(Instruction);
                ptr.* = other;
                second = ptr;
            }
            try result.append(a, .{ .repeat = .{
                .first = first,
                .second = second,
                .count = if (instruction == .partial) instruction.partial.argument else null,
                .check = std.mem.endsWith(u8, name, ".check"),
            } });
        } else if (std.mem.eql(u8, name, "Sort.with")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(operand) != 2) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            try result.append(a, .{ .sort_with = function });
        } else if (std.mem.eql(u8, name, "Each.fill")) {
            if (instruction != .partial) return error.WrongNumberOfArguments;
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (@import("runtime.zig").functionArity(operand) != 1) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            const bound = try a.create(Instruction);
            bound.* = .{ .each_fill = function };
            try result.append(a, .{ .applied = .{ .function = bound, .argument = instruction.partial.argument } });
        } else if (std.mem.eql(u8, name, "Split") or std.mem.eql(u8, name, "Partition") or std.mem.eql(u8, name, "Scan") or std.mem.eql(u8, name, "Scan.exclusive") or std.mem.eql(u8, name, "Partials") or std.mem.eql(u8, name, "Rows") or std.mem.eql(u8, name, "Each") or std.mem.eql(u8, name, "Flatmap") or std.mem.eql(u8, name, "Flatmap.tuple") or std.mem.eql(u8, name, "Reduce") or std.mem.eql(u8, name, "Accumulate") or std.mem.eql(u8, name, "Transform") or std.mem.eql(u8, name, "Monadicfold") or std.mem.eql(u8, name, "Stencil") or std.mem.eql(u8, name, "Overlap") or std.mem.eql(u8, name, "Tuples") or std.mem.eql(u8, name, "TuplesWith") or std.mem.eql(u8, name, "Table")) {
            const operand = result.pop() orelse return error.ExpectedFunction;
            if (operand == .combinator or operand == .literal) return error.ExpectedFunction;
            if ((std.mem.eql(u8, name, "Table") or std.mem.eql(u8, name, "Monadicfold")) and @import("runtime.zig").functionArity(operand) != 2) return error.WrongNumberOfArguments;
            if ((std.mem.eql(u8, name, "Flatmap") or std.mem.eql(u8, name, "Flatmap.tuple") or std.mem.eql(u8, name, "Split")) and @import("runtime.zig").functionArity(operand) != 1) return error.WrongNumberOfArguments;
            const operand_arity = @import("runtime.zig").functionArity(operand);
            if (std.mem.eql(u8, name, "Each") and operand_arity == 2) {
                std.debug.print("Each takes a monadic function: for a dyadic one use Eachl (over x, y whole) or Eachr (over y, x whole), or Table.\n", .{});
                return error.WrongNumberOfArguments;
            }
            if (std.mem.eql(u8, name, "Each") and operand_arity != 1) return error.WrongNumberOfArguments;
            const function = try a.create(Instruction);
            function.* = operand;
            var tuple_function: ?*Instruction = null;
            if (std.mem.eql(u8, name, "Tuples") or std.mem.eql(u8, name, "TuplesWith")) {
                const mapper: Instruction = if (std.mem.eql(u8, name, "TuplesWith")) result.pop() orelse return error.ExpectedFunction else .{ .primitive = "couple" };
                if (@import("runtime.zig").functionArity(operand) != 2 or @import("runtime.zig").functionArity(mapper) != 2) return error.WrongNumberOfArguments;
                tuple_function = try a.create(Instruction);
                tuple_function.?.* = mapper;
            }
            var bound: Instruction = if (std.mem.eql(u8, name, "Split")) .{ .split = function } else if (std.mem.eql(u8, name, "Partition")) .{ .partition = function } else if (std.mem.eql(u8, name, "Scan") or std.mem.eql(u8, name, "Scan.exclusive")) .{ .scan = .{ .function = function, .exclusive = std.mem.eql(u8, name, "Scan.exclusive") } } else if (std.mem.eql(u8, name, "Partials")) .{ .partials = function } else if (std.mem.eql(u8, name, "Each")) .{ .each = function } else if (std.mem.eql(u8, name, "Flatmap") or std.mem.eql(u8, name, "Flatmap.tuple")) .{ .flatmap = .{ .function = function, .tuple = std.mem.eql(u8, name, "Flatmap.tuple") } } else if (std.mem.eql(u8, name, "Rows")) .{ .rows = function } else if (std.mem.eql(u8, name, "Reduce")) .{ .reduce = function } else if (std.mem.eql(u8, name, "Accumulate") or std.mem.eql(u8, name, "Transform")) .{ .fold = .{ .function = function, .transform = std.mem.eql(u8, name, "Transform") } } else if (std.mem.eql(u8, name, "Monadicfold")) .{ .monadic_fold = function } else if (std.mem.eql(u8, name, "Overlap")) .{ .overlap = function } else if (std.mem.eql(u8, name, "Table")) .{ .table = function } else if (std.mem.eql(u8, name, "Tuples") or std.mem.eql(u8, name, "TuplesWith")) .{ .tuples = .{ .predicate = function, .function = tuple_function.? } } else .{ .stencil = .{ .function = function } };
            // Bind the component axis before applying the seed.
            if (component) |c| {
                const selected = try a.create(Instruction);
                selected.* = bound;
                bound = .{ .component = .{ .function = selected, .dimensions = c.dimensions, .leading_axes = c.leading_axes, .type_shape = c.type_shape, .y = c.y } };
                component = null;
            }
            if (instruction == .partial) {
                const scope = try a.create(Instruction);
                scope.* = .{ .scope = .{ .arity = 2, .instructions = try a.dupe(Instruction, &.{bound}) } };
                bound = .{ .applied = .{ .function = scope, .argument = instruction.partial.argument } };
            }
            try result.append(a, bound);
        } else {
            if (instruction == .primitive and isFilledTriadic(name)) return error.WrongNumberOfArguments;
            if (instruction == .primitive or instruction == .partial) _ = try @import("primitives.zig").requireArity(name);
            try result.append(a, instruction);
        }
        if (if (std.mem.eql(u8, name, "Tuples") or std.mem.eql(u8, name, "TuplesWith")) null else component) |c| {
            const bound = &result.items[result.items.len - 1];
            const function = try a.create(Instruction);
            function.* = bound.*;
            bound.* = .{ .component = .{ .function = function, .dimensions = c.dimensions, .leading_axes = c.leading_axes, .type_shape = c.type_shape, .y = c.y } };
        }
        if (dynamic) |application| {
            const bound = &result.items[result.items.len - 1];
            const function = try a.create(Instruction);
            const bound_component = if (bound.* == .component) bound.component else null;
            const inner = if (bound_component) |c| c.function.* else bound.*;
            function.* = switch (inner) {
                .partial => |partial| .{ .primitive = partial.name },
                .applied => |applied| applied.function.*,
                .repeat => |repeat| .{ .repeat = .{ .first = repeat.first, .second = repeat.second, .check = repeat.check } },
                else => return error.ExpectedFunction,
            };
            if (bound_component) |c| {
                const selected = try a.create(Instruction);
                selected.* = function.*;
                function.* = .{ .component = .{ .function = selected, .dimensions = c.dimensions, .leading_axes = c.leading_axes, .type_shape = c.type_shape, .y = c.y } };
            }
            if (dynamic_first) {
                const unflipped = try a.create(Instruction);
                unflipped.* = function.*;
                function.* = .{ .flip = unflipped };
            }
            bound.* = .{ .dynamic_applied = .{ .function = function, .argument = application.argument } };
        }
    }
    if (!argument_list) for (result.items) |item| if (item == .arguments) {
        std.debug.print("`[{{...}}]` holds the arguments of a HOF; to fan out, write `Fanout [{{f g h}}]`.\n", .{});
        return error.InvalidSyntax;
    };
    std.mem.reverse(Instruction, result.items);
    return result.toOwnedSlice(a);
}

fn array(a: std.mem.Allocator, lexer: *Lexer, names: *const std.StringHashMapUnmanaged(Instruction)) anyerror!Value {
    var lookahead = lexer.*;
    var depth: usize = 0;
    while (try lookahead.next()) |token| {
        if (std.mem.eql(u8, token, "]") and depth == 0) break;
        if (depth == 0 and std.mem.eql(u8, token, "|>")) {
            const body = try sequence(a, lexer, "]", false, true, names);
            if (body.len != 1) return error.InvalidSyntax;
            const value = try @import("runtime.zig").evaluateConstant(a, body[0]);
            if (value.tuple != null) return error.ExpectedArray;
            return value;
        }
        if (isOpen(token)) depth += 1;
        if (isClose(token)) {
            if (depth == 0) return error.InvalidSyntax;
            depth -= 1;
        }
    }
    var data: std.ArrayList(f64) = .empty;
    var count: usize = 0;
    var child_shape: ?[]const usize = null;
    while (try lexer.next()) |token| {
        if (std.mem.eql(u8, token, "]")) {
            const shape = try a.alloc(usize, 1 + (if (child_shape) |s| s.len else @as(usize, 0)));
            shape[0] = count;
            if (child_shape) |s| @memcpy(shape[1..], s);
            return .{ .data = try data.toOwnedSlice(a), .shape = shape };
        }
        const child = (try strand(a, lexer, token, names)) orelse return error.InvalidNumber;
        if (child.tuple != null) return error.ExpectedArray;
        if (child_shape) |s| {
            if (!std.mem.eql(usize, s, child.shape)) return error.RaggedArray;
        } else child_shape = child.shape;
        try data.appendSlice(a, child.data);
        count += 1;
    }
    return error.UnclosedArray;
}

// Tuple literals use a prefix to distinguish them from monadic scopes.
fn tuple(a: std.mem.Allocator, lexer: *Lexer, names: *const std.StringHashMapUnmanaged(Instruction)) anyerror!Value {
    const open = (try lexer.next()) orelse return error.InvalidSyntax;
    if (!std.mem.eql(u8, open, "(")) return error.InvalidSyntax;
    var items: std.ArrayList(Value) = .empty;
    var token = (try lexer.next()) orelse return error.InvalidSyntax;
    if (std.mem.eql(u8, token, ")")) return .{ .tuple = try items.toOwnedSlice(a) };
    while (true) {
        const item = (try strand(a, lexer, token, names)) orelse return error.ExpectedLiteral;
        try items.append(a, item);
        const separator = (try lexer.next()) orelse return error.InvalidSyntax;
        if (std.mem.eql(u8, separator, ")")) return .{ .tuple = try items.toOwnedSlice(a) };
        if (!std.mem.eql(u8, separator, ",")) return error.InvalidSyntax;
        token = (try lexer.next()) orelse return error.ExpectedLiteral;
    }
}

// Strands stack equally shaped literals along a new leading axis.
fn isValue(value: Instruction) bool {
    return value == .literal or value == .variable or value == .expression or value == .aggregate;
}

fn foldValue(a: std.mem.Allocator, value: Instruction) anyerror!Instruction {
    const constant = switch (value) {
        .literal => return value,
        .expression => |e| for (e.arguments) |arg| {
            if (arg != .literal) break false;
        } else true,
        .aggregate => |e| for (e.items) |arg| {
            if (arg != .literal) break false;
        } else true,
        else => false,
    };
    if (!constant) return value;
    // Literal arguments are not enough: the body may capture a variable, as in `lambda "s" |> f,_x`.
    const folded = @import("runtime.zig").evaluateConstant(a, .{ .scope = .{ .arity = 1, .instructions = try a.dupe(Instruction, &.{value}), .default_arguments = try a.dupe(Value, &.{.{ .data = &.{0} }}) } }) catch |err| switch (err) {
        error.UnboundVariable => return value,
        else => return err,
    };
    return .{ .literal = folded };
}

/// Passed as `minimum` for the argument of `f^v`: a following `^` binds the next argument
/// (`f^a^b` is x -> f(a, b, x)) instead of raising to a power, so a power there needs parentheses.
const caret_argument: u8 = 0xff;

fn valueExpression(a: std.mem.Allocator, lexer: *Lexer, token: []const u8, names: *const std.StringHashMapUnmanaged(Instruction), requested_minimum: u8) anyerror!?Instruction {
    const stop_at_power = requested_minimum == caret_argument;
    const minimum: u8 = if (stop_at_power) 0 else requested_minimum;
    var left: Instruction = blk: {
        // As in Python, `^` binds tighter than a leading minus: `-2^2` is `-(2^2)`.
        const signed_base = !stop_at_power and token.len > 1 and token[0] == '-' and next_is_power: {
            var look = lexer.*;
            const op = (try look.next()) orelse break :next_is_power false;
            break :next_is_power std.mem.eql(u8, op, "^");
        };
        if (std.mem.eql(u8, token, "-") or signed_base) {
            const operand_token = if (signed_base) token[1..] else (try lexer.next()) orelse return error.ExpectedLiteral;
            const operand = (try valueExpression(a, lexer, operand_token, names, 7)) orelse return error.ExpectedLiteral;
            break :blk try foldValue(a, .{ .expression = .{
                .arguments = try a.dupe(Instruction, &.{operand}),
                .body = try a.dupe(Instruction, &.{.{ .primitive = "negate" }}),
            } });
        }
        if (std.mem.eql(u8, token, "(")) {
            // `(arg1 arg2 |> f g)` is a pipeline value.
            var look = lexer.*;
            var depth: usize = 0;
            while (try look.next()) |t| {
                if (depth == 0 and std.mem.eql(u8, t, ")")) break;
                if (depth == 0 and std.mem.eql(u8, t, "|>")) {
                    const body = try sequence(a, lexer, ")", false, true, names);
                    if (body.len != 1) return error.InvalidSyntax;
                    break :blk if (body[0] == .scope) .{ .literal = try @import("runtime.zig").evaluateConstant(a, body[0]) } else body[0];
                }
                if (isOpen(t)) depth += 1;
                if (isClose(t)) {
                    if (depth == 0) break;
                    depth -= 1;
                }
            }
            const next = (try lexer.next()) orelse return error.ExpectedLiteral;
            const inner = (try valueExpression(a, lexer, next, names, 0)) orelse return error.ExpectedLiteral;
            const close = (try lexer.next()) orelse return error.InvalidSyntax;
            if (!std.mem.eql(u8, close, ")")) return error.InvalidSyntax;
            break :blk inner;
        }
        if (std.mem.eql(u8, token, "[") or std.mem.eql(u8, token, "tup")) {
            const is_tuple = std.mem.eql(u8, token, "tup");
            if (is_tuple) {
                const open = (try lexer.next()) orelse return error.InvalidSyntax;
                if (!std.mem.eql(u8, open, "(")) return error.InvalidSyntax;
            } else {
                // Preserve the existing array pipeline syntax.
                var look = lexer.*;
                var depth: usize = 0;
                while (try look.next()) |t| {
                    if (depth == 0 and std.mem.eql(u8, t, "]")) break;
                    if (depth == 0 and std.mem.eql(u8, t, "|>")) {
                        const body = try sequence(a, lexer, "]", false, true, names);
                        if (body.len != 1) return error.InvalidSyntax;
                        break :blk if (body[0] == .scope) .{ .literal = try @import("runtime.zig").evaluateConstant(a, body[0]) } else body[0];
                    }
                    if (std.mem.eql(u8, t, "[")) depth += 1;
                    if (std.mem.eql(u8, t, "]")) depth -= 1;
                }
            }
            var items: std.ArrayList(Instruction) = .empty;
            const close = if (is_tuple) ")" else "]";
            while (true) {
                const next = (try lexer.next()) orelse return error.UnclosedArray;
                if (std.mem.eql(u8, next, close)) break;
                if (is_tuple and items.items.len > 0) {
                    if (!std.mem.eql(u8, next, ",")) return error.InvalidSyntax;
                    const child = (try lexer.next()) orelse return error.ExpectedLiteral;
                    try items.append(a, (try valueExpression(a, lexer, child, names, 0)) orelse return error.ExpectedLiteral);
                } else try items.append(a, (try valueExpression(a, lexer, next, names, 0)) orelse return error.ExpectedLiteral);
            }
            break :blk try foldValue(a, .{ .aggregate = .{ .items = try items.toOwnedSlice(a), .tuple = is_tuple } });
        }
        // Calls are value atoms; keep spaced parentheses available to function trains.
        if (!std.mem.eql(u8, token, "tup")) {
            var look = lexer.*;
            const open = try look.next();
            if (open != null and std.mem.eql(u8, open.?, "(") and look.offset - 1 == lexer.offset) {
                var function_lexer: Lexer = .{ .source = token };
                const body = try sequence(a, &function_lexer, null, false, true, names);
                if (body.len != 1 or isValue(body[0])) return error.ExpectedFunction;
                lexer.* = look;
                var arguments: std.ArrayList(Instruction) = .empty;
                var next = (try lexer.next()) orelse return error.InvalidSyntax;
                if (!std.mem.eql(u8, next, ")")) {
                    while (true) {
                        try arguments.append(a, (try valueExpression(a, lexer, next, names, 0)) orelse return error.ExpectedLiteral);
                        const separator = (try lexer.next()) orelse return error.InvalidSyntax;
                        if (std.mem.eql(u8, separator, ")")) break;
                        if (!std.mem.eql(u8, separator, ",")) return error.InvalidSyntax;
                        next = (try lexer.next()) orelse return error.ExpectedLiteral;
                    }
                }
                if (arguments.items.len != @import("runtime.zig").functionArity(body[0])) return error.WrongNumberOfArguments;
                try validateCombinatorArity(body, arguments.items.len);
                break :blk try foldValue(a, .{ .expression = .{ .arguments = try arguments.toOwnedSlice(a), .body = body } });
            }
        }
        if (names.get(token)) |v| {
            if (!isValue(v)) return null;
            break :blk v;
        }
        break :blk .{ .literal = (try literal(a, token)) orelse return null };
    };
    while (true) {
        const offset = lexer.offset;
        const op = (try lexer.next()) orelse break;
        const adjacent = lexer.offset - op.len == offset;
        const precedence: u8 = if (std.mem.eql(u8, op, "_")) 1 else if (std.mem.eql(u8, op, "||")) 2 else if (std.mem.eql(u8, op, "&&")) 3 else if (std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, ">")) 4 else if (std.mem.eql(u8, op, "+") or std.mem.eql(u8, op, "-")) 5 else if (std.mem.eql(u8, op, "/") or std.mem.eql(u8, op, "*")) 6 else if (std.mem.eql(u8, op, "^")) 7 else 0;
        // A signed numeric token immediately following an atom is subtraction.
        const signed = adjacent and op.len > 1 and op[0] == '-' and op[1] != '>';
        const rank: u8 = if (signed) 5 else precedence;
        if (rank == 0 or rank < minimum or (stop_at_power and precedence == 7)) {
            lexer.offset = offset;
            break;
        }
        const next = if (signed) op[1..] else (try lexer.next()) orelse return error.ExpectedLiteral;
        // `^` is right associative, like Python's `**`.
        const right = (try valueExpression(a, lexer, next, names, if (rank == 7) rank else rank + 1)) orelse return error.ExpectedLiteral;
        if (precedence == 1) {
            var items: std.ArrayList(Instruction) = .empty;
            try items.appendSlice(a, &.{ left, right });
            while (true) {
                const before = lexer.offset;
                const separator = try lexer.next();
                if (separator == null or !std.mem.eql(u8, separator.?, "_")) {
                    lexer.offset = before;
                    break;
                }
                const child = (try lexer.next()) orelse return error.ExpectedLiteral;
                try items.append(a, (try valueExpression(a, lexer, child, names, 2)) orelse return error.ExpectedLiteral);
            }
            left = try foldValue(a, .{ .aggregate = .{ .items = try items.toOwnedSlice(a) } });
        } else {
            const name: []const u8 = if (signed or op[0] == '-') "sub" else switch (op[0]) {
                '+' => "add",
                '*' => "mul",
                '/' => "div",
                '<' => "less",
                '>' => "greater",
                '&' => "and",
                '|' => "or",
                '^' => "power",
                else => unreachable,
            };
            left = try foldValue(a, .{ .expression = .{ .arguments = try a.dupe(Instruction, &.{ left, right }), .body = try a.dupe(Instruction, &.{.{ .primitive = name }}) } });
        }
    }
    return left;
}

fn strand(a: std.mem.Allocator, lexer: *Lexer, token: []const u8, names: *const std.StringHashMapUnmanaged(Instruction)) anyerror!?Value {
    const value = (try valueExpression(a, lexer, token, names, 0)) orelse return null;
    return if (value == .literal) value.literal else null;
}

fn namedLiteral(a: std.mem.Allocator, token: []const u8, names: *const std.StringHashMapUnmanaged(Instruction)) !?Value {
    if (names.get(token)) |definition| {
        if (definition == .literal) return definition.literal;
        return null;
    }
    return literal(a, token);
}

fn literal(a: std.mem.Allocator, token: []const u8) !?Value {
    if (std.mem.eql(u8, token, "null")) return .{ .data = try a.dupe(f64, &.{std.math.nan(f64)}) };
    if (std.mem.eql(u8, token, "i")) return .{ .data = try a.dupe(f64, &.{ 0, 1 }), .shape = try a.dupe(usize, &.{2}) };
    if (std.mem.eql(u8, token, ":")) return .{ .data = try a.dupe(f64, &.{@import("runtime.zig").slice}) };
    if (std.mem.eql(u8, token, "inf") or std.mem.eql(u8, token, "-inf") or std.mem.eql(u8, token, "∞") or std.mem.eql(u8, token, "-∞"))
        return .{ .data = try a.dupe(f64, &.{if (token[0] == '-') -std.math.inf(f64) else std.math.inf(f64)}), .shape = &.{} };
    if (token[0] == '@' or token[0] == '"' or token[0] == '$') {
        const character = token[0] == '@';
        const multiline = token[0] == '$';
        const raw_character = character and token[1] != '\\';
        const quoted = if (character) try std.mem.concat(a, u8, &.{ "\"", token[1..], "\"" }) else token;
        defer if (character) a.free(quoted);
        const decoded = if (multiline) try multilineString(a, token) else if (raw_character) try a.dupe(u8, token[1..]) else try std.zig.string_literal.parseAlloc(a, quoted);
        defer a.free(decoded);
        const view = try std.unicode.Utf8View.init(decoded);
        var iterator = view.iterator();
        var data: std.ArrayList(f64) = .empty;
        errdefer data.deinit(a);
        while (iterator.nextCodepoint()) |cp| try data.append(a, @floatFromInt(cp));
        if (character and data.items.len != 1) return error.InvalidCharacterLiteral;
        const shape = if (character) &.{} else try a.dupe(usize, &.{data.items.len});
        return .{ .data = try data.toOwnedSlice(a), .shape = shape };
    }
    const n = std.fmt.parseFloat(f64, token) catch return null;
    if (!std.math.isFinite(n)) return error.InvalidInput;
    return .{ .data = try a.dupe(f64, &.{n}), .shape = &.{} };
}

fn multilineString(a: std.mem.Allocator, token: []const u8) ![]const u8 {
    var decoded: std.ArrayList(u8) = .empty;
    errdefer decoded.deinit(a);
    var lines = std.mem.splitScalar(u8, token, '\n');
    var first = true;
    while (lines.next()) |line| {
        const content = if (first) line else std.mem.trimStart(u8, line, " \t");
        if (!first) try decoded.append(a, '\n');
        try decoded.appendSlice(a, std.mem.trimEnd(u8, content[2..], "\r"));
        first = false;
    }
    return decoded.toOwnedSlice(a);
}

fn shadowed(name: []const u8) error{ShadowedNamesNotAllowed} {
    std.debug.print("shadowed names not allowed: {s}\n", .{name});
    return error.ShadowedNamesNotAllowed;
}

// A strand adds an array level: [x_y u_v] matches [[x y] [u v]].
fn parsePattern(a: std.mem.Allocator, lexer: *Lexer, names: *std.StringHashMapUnmanaged(Instruction), split_names: bool) anyerror!Pattern {
    const first = try patternAtom(a, lexer, names, split_names);
    if (!split_names) return first;
    var items: std.ArrayList(Pattern) = .empty;
    while (true) {
        const offset = lexer.offset;
        const separator = try lexer.next();
        if (separator == null or !std.mem.eql(u8, separator.?, "_")) {
            lexer.offset = offset;
            break;
        }
        if (items.items.len == 0) try items.append(a, first);
        try items.append(a, try patternAtom(a, lexer, names, true));
    }
    return if (items.items.len == 0) first else .{ .items = try items.toOwnedSlice(a) };
}

fn patternAtom(a: std.mem.Allocator, lexer: *Lexer, names: *std.StringHashMapUnmanaged(Instruction), split_names: bool) anyerror!Pattern {
    var token = (try lexer.next()) orelse return error.InvalidSyntax;
    if (std.mem.endsWith(u8, token, "`")) {
        var function_lexer: Lexer = .{ .source = token[0 .. token.len - 1] };
        const functions = try sequence(a, &function_lexer, null, false, false, names);
        if (functions.len != 1 or isValue(functions[0])) return error.ExpectedFunction;
        if (@import("runtime.zig").functionArity(functions[0]) != 1) return error.WrongNumberOfArguments;
        const inner_start = lexer.offset;
        const next = (try lexer.next()) orelse return error.InvalidSyntax;
        const grouped = std.mem.eql(u8, next, "(");
        if (!grouped) lexer.offset = inner_start;
        const inner = try a.create(Pattern);
        inner.* = try patternAtom(a, lexer, names, split_names);
        if (inner.* == .rest) return error.InvalidSyntax;
        if (grouped) {
            const close = (try lexer.next()) orelse return error.InvalidSyntax;
            if (!std.mem.eql(u8, close, ")")) return error.InvalidSyntax;
        }
        return .{ .extractor = .{ .function = functions[0], .pattern = inner } };
    }
    // Expose strand separators inside array patterns.
    if (if (split_names) std.mem.indexOfScalar(u8, token, '_') else null) |index| {
        lexer.offset -= token.len - index;
        token = token[0..index];
    }
    const rest = std.mem.eql(u8, token, "*");
    if (rest) token = (try lexer.next()) orelse return error.InvalidSyntax;
    if (std.mem.eql(u8, token, "[")) {
        if (rest) return error.InvalidSyntax;
        var items: std.ArrayList(Pattern) = .empty;
        while (true) {
            const offset = lexer.offset;
            const next = (try lexer.next()) orelse return error.InvalidSyntax;
            if (std.mem.eql(u8, next, "]")) break;
            lexer.offset = offset;
            const item = try parsePattern(a, lexer, names, true);
            if (item == .rest) {
                for (items.items) |previous| if (previous == .rest) return error.InvalidSyntax;
            }
            try items.append(a, item);
        }
        return .{ .items = try items.toOwnedSlice(a) };
    }
    if (!validName(token)) {
        std.debug.print("Invalid parameter name '{s}'\n", .{token});
        return error.InvalidFunctionName;
    }
    if (names.contains(token) or @import("primitives.zig").known(token) or
        std.mem.eql(u8, token, "tup")) return shadowed(token);
    // Calls see their caller's bindings, so each parameter gets its own name: different
    // functions may reuse a name, and a lambda passed into a call still sees its own binding.
    placeholder_count += 1;
    const unique = try std.fmt.allocPrint(a, "{s}#{d}", .{ token, placeholder_count });
    try names.put(a, token, .{ .variable = unique });
    return if (rest) .{ .rest = unique } else .{ .name = unique };
}

const PlaceholderForm = enum {
    /// `lambda ...`: a value expression of `_x`, monadic.
    value_x,
    /// `lambda lambda ...`: a value expression of `_x` and `_y`, dyadic.
    value_xy,
    /// `lambda\ ...`: a monadic function of `_x`, applied to the second argument.
    curry_x,
    /// `\lambda ...`: a monadic function of `_y`, applied to the first argument.
    curry_y,
    /// `lambda\\ ...`: a dyadic function of `_x`, applied to the second and third arguments.
    triadic_x,
    /// `\lambda\ ...`: a dyadic function of `_y`, applied to the first and third arguments.
    triadic_y,
    /// `\\lambda ...`: a dyadic function of `_z`, applied to the first and second arguments.
    triadic_z,

    fn isTriadic(form: PlaceholderForm) bool {
        return form == .triadic_x or form == .triadic_y or form == .triadic_z;
    }

    /// The placeholders the form binds.
    fn placeholders(form: PlaceholderForm) []const []const u8 {
        return switch (form) {
            .value_x, .curry_x, .triadic_x => &.{"_x"},
            .value_xy => &.{ "_x", "_y" },
            .curry_y, .triadic_y => &.{"_y"},
            .triadic_z => &.{"_z"},
        };
    }

    /// The argument a triadic form binds its placeholder to.
    fn triadicIndex(form: PlaceholderForm) usize {
        return switch (form) {
            .triadic_y => 1,
            .triadic_z => 2,
            else => 0,
        };
    }
};

fn isTriadic(instruction: Instruction) bool {
    return instruction == .scope and instruction.scope.arity == 3;
}

/// Triadic primitives whose last argument, the fill, is bound with `,` to make a dyadic function.
fn isFilledTriadic(name: []const u8) bool {
    return std.mem.eql(u8, name, "pad") or std.mem.eql(u8, name, "reshape.fill") or std.mem.eql(u8, name, "pickor") or std.mem.eql(u8, name, "rotate.fill");
}

fn filledTriadic(name: []const u8, fill: *const Instruction) Instruction {
    if (std.mem.eql(u8, name, "pad")) return .{ .pad = fill };
    if (std.mem.eql(u8, name, "reshape.fill")) return .{ .reshape_fill = fill };
    if (std.mem.eql(u8, name, "rotate.fill")) return .{ .rotate_fill = fill };
    return .{ .pick_or = fill };
}

// Bind the first (`f^v`) or last (`f,v`) argument of the triadic function at `previous`,
// leaving a dyadic function.
fn bindTriadic(a: std.mem.Allocator, lexer: *Lexer, names: *const std.StringHashMapUnmanaged(Instruction), previous: *Instruction, leading: bool) !void {
    const token = (try lexer.next()) orelse return error.ExpectedLiteral;
    const argument = try a.create(Instruction);
    argument.* = (try valueExpression(a, lexer, token, names, if (leading) caret_argument else 0)) orelse return error.ExpectedLiteral;
    const middle = argument.*;
    const last = if (leading) null else try nextCommaArgument(a, lexer, names);
    if (last) |value| argument.* = value;
    const function = try a.create(Instruction);
    function.* = previous.*;
    previous.* = .{ .triadic_applied = .{ .function = function, .argument = argument, .leading = leading } };
    // `f,a,b` is x -> f(x, a, b): with a second `,`, the first argument is the middle one.
    if (last != null) try bindMiddle(a, previous, middle);
}

// Parse the argument of a `,` that immediately follows, if there is one.
fn nextCommaArgument(a: std.mem.Allocator, lexer: *Lexer, names: *const std.StringHashMapUnmanaged(Instruction)) !?Instruction {
    var look = lexer.*;
    const separator = (try look.next()) orelse return null;
    if (!std.mem.eql(u8, separator, ",")) return null;
    lexer.* = look;
    const token = (try lexer.next()) orelse return error.ExpectedLiteral;
    return (try valueExpression(a, lexer, token, names, 0)) orelse return error.ExpectedLiteral;
}

// Bind the second argument of the dyadic function at `previous`.
fn bindMiddle(a: std.mem.Allocator, previous: *Instruction, middle: Instruction) !void {
    const function = try a.create(Instruction);
    function.* = previous.*;
    const argument = try a.create(Instruction);
    argument.* = middle;
    previous.* = .{ .dynamic_applied = .{ .function = function, .argument = argument } };
}

// Recognize the head of a placeholder lambda at `token` and consume the rest of it.
// `lambda\`, `\lambda`, `lambda\\`, `\lambda\` and `\\lambda` are written without a space.
fn placeholderLambdaForm(lexer: *Lexer, token: []const u8) !?PlaceholderForm {
    const backslashes = std.mem.eql(u8, token, "\\") or std.mem.eql(u8, token, "\\\\");
    if (!backslashes and !isKeyword(token, "lambda")) return null;
    var look = lexer.*;
    const next = (try look.next()) orelse return if (isKeyword(token, "lambda")) .value_x else null;
    const adjacent = look.offset - next.len == lexer.offset;
    if (backslashes) {
        if (!adjacent or !isKeyword(next, "lambda")) return null;
        lexer.* = look;
        if (token.len == 2) return .triadic_z;
        var after = look;
        if (try after.next()) |closing| if (after.offset - closing.len == look.offset and std.mem.eql(u8, closing, "\\")) {
            lexer.* = after;
            return .triadic_y;
        };
        return .curry_y;
    }
    if (!isKeyword(token, "lambda")) return null;
    if (isKeyword(next, "lambda")) {
        lexer.* = look;
        return .value_xy;
    }
    if (adjacent and std.mem.eql(u8, next, "\\")) {
        lexer.* = look;
        return .curry_x;
    }
    if (adjacent and std.mem.eql(u8, next, "\\\\")) {
        lexer.* = look;
        return .triadic_x;
    }
    return .value_x;
}

// Bind the placeholders of `form` in both spellings to variables that users cannot name.
// A placeholder lambda's body runs to the end of the enclosing scope.
fn placeholderParameters(a: std.mem.Allocator, form: PlaceholderForm, lexer: Lexer, names: *std.StringHashMapUnmanaged(Instruction)) ![]const Pattern {
    var look = lexer;
    var depth: usize = 0;
    while (try look.next()) |token| {
        if (isOpen(token)) depth += 1;
        if (isClose(token)) {
            if (depth == 0) break;
            depth -= 1;
        }
        if (isKeyword(token, "lambda")) {
            std.debug.print("Placeholder lambdas cannot be nested: use `->` for the inner lambda.\n", .{});
            return error.NestedLambda;
        }
        const placeholder = isKeyword(token, "_x") or isKeyword(token, "_y") or isKeyword(token, "_z");
        const bound = for (form.placeholders()) |name| {
            if (isKeyword(token, name)) break true;
        } else false;
        if (placeholder and !bound) {
            std.debug.print("`{s}` is not bound here: `lambda` and `lambda\\` use `_x`, `\\lambda` uses `_y`, `lambda lambda` uses both,\n`lambda\\\\` uses `_x`, `\\lambda\\` uses `_y` and `\\\\lambda` uses `_z`.\n", .{token});
            return error.InvalidSyntax;
        }
    }
    const placeholders = form.placeholders();
    const parameters = try a.alloc(Pattern, placeholders.len);
    for (placeholders, parameters) |placeholder, *parameter| {
        // Calls see their caller's bindings, so each lambda's placeholders get their own name:
        // a named function using `_y` can then be called inside another `_y` lambda.
        placeholder_count += 1;
        const unique = try std.fmt.allocPrint(a, "{s}#{d}", .{ placeholder, placeholder_count });
        parameter.* = .{ .name = unique };
        try names.put(a, placeholder, .{ .variable = unique });
        try names.put(a, fmt.unicodeLambdaName(placeholder).?, .{ .variable = unique });
    }
    return parameters;
}

var placeholder_count: usize = 0;

/// A parameter's name without the suffix that makes it unique, for messages.
pub fn displayName(name: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, name, '#')) |end| return name[0..end];
    return name;
}

fn lambdaParameters(a: std.mem.Allocator, lexer: *Lexer, names: *std.StringHashMapUnmanaged(Instruction)) ![]const Pattern {
    var look = lexer.*;
    var found = false;
    var extractor_depth: usize = 0;
    var extractor_open = false;
    while (try look.next()) |token| {
        if (std.mem.eql(u8, token, "->")) {
            found = true;
            break;
        }
        if (std.mem.endsWith(u8, token, "`")) {
            extractor_open = true;
            continue;
        }
        if (extractor_open and std.mem.eql(u8, token, "(")) {
            extractor_depth += 1;
            extractor_open = false;
            continue;
        }
        extractor_open = false;
        if (extractor_depth > 0 and std.mem.eql(u8, token, ")")) {
            extractor_depth -= 1;
            continue;
        }
        if (!validName(token) and !std.mem.eql(u8, token, "[") and !std.mem.eql(u8, token, "]") and !std.mem.eql(u8, token, ",") and !std.mem.eql(u8, token, "_") and !std.mem.eql(u8, token, "*")) break;
    }
    if (!found) return &.{};
    var parameters: std.ArrayList(Pattern) = .empty;
    while (true) {
        const parameter = try parsePattern(a, lexer, names, false);
        if (parameter == .rest) return error.InvalidSyntax;
        try parameters.append(a, parameter);
        const separator = (try lexer.next()) orelse return error.InvalidSyntax;
        if (std.mem.eql(u8, separator, "->")) break;
        if (!std.mem.eql(u8, separator, ",")) return error.InvalidSyntax;
    }
    return parameters.toOwnedSlice(a);
}
