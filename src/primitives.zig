const std = @import("std");
const Value = @import("runtime.zig").Value;
pub const Function = *const fn (std.mem.Allocator, Value, Value) anyerror!Value;
pub const inverses = std.StaticStringMap([]const u8).initComptime(.{
    .{ "base10", "antibase10" },
    .{ "antibase10", "base10" },
});
/// Inverses of dyadic primitives with their first argument bound, e.g. `base,10` is undone by `antibase,10`.
pub const partial_inverses = std.StaticStringMap([]const u8).initComptime(.{
    .{ "add", "sub" },
    .{ "sub", "add" },
    .{ "base", "antibase" },
    .{ "antibase", "base" },
    .{ "split", "antisplit" },
    .{ "antisplit", "split" },
});
/// Anti inverses: `log,b` (the base-`b` logarithm) is undone by `Flip,b power` (`b` raised to it),
/// and `Flip,b power` by `log,b`. The bound argument moves to the other side.
pub const anti_inverses = std.StaticStringMap([]const u8).initComptime(.{
    .{ "log", "power" },
});

comptime {
    for ([_]@TypeOf(inverses){ inverses, partial_inverses }) |map| {
        for (map.keys(), map.values()) |name, inverse| {
            const original = map.get(inverse) orelse @compileError("Missing inverse mapping");
            if (!std.mem.eql(u8, name, original)) @compileError("Inverse mapping must be an involution");
        }
    }
}
const Format = @import("logging.zig").Format;
pub const DebugFormats = struct { x: Format = .numbers, y: Format = .numbers, o: Format = .numbers };

const DebugTargets = struct { x: bool = false, y: bool = false, o: bool = false };

/// `x`, `y`, `o`, `xy`, `xo`, `yo` or `xyo`: which of the arguments and result a suffix sets.
fn debugTargets(part: []const u8) ?DebugTargets {
    var targets: DebugTargets = .{};
    var rest = part;
    if (std.mem.startsWith(u8, rest, "x")) {
        targets.x = true;
        rest = rest[1..];
    }
    if (std.mem.startsWith(u8, rest, "y")) {
        targets.y = true;
        rest = rest[1..];
    }
    if (std.mem.startsWith(u8, rest, "o")) {
        targets.o = true;
        rest = rest[1..];
    }
    if (rest.len != 0 or rest.len == part.len) return null;
    return targets;
}

/// `Debug` followed by suffixes: `.str`, `.complex`, `.vec` or `.shape` set every format,
/// `.x.str`, `.y.complex`, `.o.shape`, `.xy.str`, `.yo.shape`, ... set the format of
/// the named ones of x, y and the result.
/// The suffixes apply left to right, e.g. `Debug.str.o.shape`. `Debugshape` is `Debug.shape`.
pub fn debugFormats(name: []const u8) ?DebugFormats {
    if (std.mem.eql(u8, name, "Debugshape")) return .{ .x = .shape, .y = .shape, .o = .shape };
    if (!std.mem.startsWith(u8, name, "Debug")) return null;
    var formats: DebugFormats = .{};
    var parts = std.mem.splitScalar(u8, name["Debug".len..], '.');
    if (parts.next().?.len != 0) return null;
    while (parts.next()) |part| {
        const targets = debugTargets(part);
        const format_name = if (targets != null) parts.next() orelse return null else part;
        const format: Format = if (std.mem.eql(u8, format_name, "str")) .strings else if (std.mem.eql(u8, format_name, "complex")) .complex else if (std.mem.eql(u8, format_name, "vec")) .vec else if (std.mem.eql(u8, format_name, "shape")) .shape else return null;
        const t = targets orelse DebugTargets{ .x = true, .y = true, .o = true };
        if (t.x) formats.x = format;
        if (t.y) formats.y = format;
        if (t.o) formats.o = format;
    }
    return formats;
}

/// `Dump`, `Dump.str`, `Dump.complex`, `Dump.vec` or `Dump.shape`: the format `Dump f` prints `f x` in.
pub fn dumpFormat(name: []const u8) ?Format {
    if (std.mem.eql(u8, name, "Dump")) return .numbers;
    if (!std.mem.startsWith(u8, name, "Dump.")) return null;
    const suffix = name["Dump.".len..];
    if (std.mem.eql(u8, suffix, "str")) return .strings;
    if (std.mem.eql(u8, suffix, "complex")) return .complex;
    if (std.mem.eql(u8, suffix, "vec")) return .vec;
    if (std.mem.eql(u8, suffix, "shape")) return .shape;
    return null;
}

pub fn arity(name: []const u8) ?usize {
    if (dumpFormat(name) != null) return 1;
    if (std.mem.eql(u8, name, "Recurse") or std.mem.eql(u8, name, "Recurse1")) return 1;
    if (std.mem.eql(u8, name, "conjugate")) return 1;
    if (std.mem.eql(u8, name, "Fanout") or std.mem.eql(u8, name, "Match") or std.mem.eql(u8, name, "Switch") or std.mem.eql(u8, name, "Where")) return 1;
    if (std.mem.eql(u8, name, "Piecewise")) return 2;
    if (debugFormats(name) != null) return 2;
    if (std.mem.eql(u8, name, "InnerProduct")) return 2;
    if (std.mem.eql(u8, name, "pad") or std.mem.eql(u8, name, "reshape.fill") or std.mem.eql(u8, name, "pickor") or std.mem.eql(u8, name, "rotate.fill")) return 3;
    if (std.mem.eql(u8, name, "Each.fill")) return 2;
    if (std.mem.eql(u8, name, "literal_eval")) return 1;
    if (std.mem.eql(u8, name, "literal_eval.pad")) return 2;
    if (std.mem.eql(u8, name, "deduplicate") or std.mem.eql(u8, name, "unkeep") or std.mem.eql(u8, name, "all_equal")) return 1;
    if (std.mem.eql(u8, name, "eye")) return 1;
    if (std.mem.eql(u8, name, "shape")) return 1;
    if (std.mem.eql(u8, name, "adjacency_matrix")) return 1;
    if (std.mem.eql(u8, name, "where") or std.mem.eql(u8, name, "unwhere")) return 1;
    if (std.mem.eql(u8, name, "rise") or std.mem.eql(u8, name, "fall")) return 1;
    if (std.mem.eql(u8, name, "squeeze") or std.mem.eql(u8, name, "canonicalize.intervals")) return 1;
    if (std.mem.eql(u8, name, "strip")) return 1;
    if (std.mem.eql(u8, name, "debug") or std.mem.eql(u8, name, "debugshape") or std.mem.eql(u8, name, "debug.shape") or std.mem.eql(u8, name, "debug.str") or std.mem.eql(u8, name, "debug.complex") or std.mem.eql(u8, name, "debug.vec")) return 1;
    if (std.mem.eql(u8, name, "not") or std.mem.eql(u8, name, "negate") or std.mem.eql(u8, name, "sign") or std.mem.eql(u8, name, "inv") or std.mem.eql(u8, name, "round") or std.mem.eql(u8, name, "ceil") or std.mem.eql(u8, name, "radical")) return 1;
    if (std.mem.eql(u8, name, "sort") or std.mem.eql(u8, name, "lexisort")) return 1;
    if (std.mem.eql(u8, name, "first") or std.mem.eql(u8, name, "second")) return 1;
    if (std.mem.eql(u8, name, "last.row") or std.mem.eql(u8, name, "pseudoinverse")) return 1;
    if (std.mem.eql(u8, name, "reverse") or std.mem.eql(u8, name, "deshape") or std.mem.eql(u8, name, "deshape.mat") or std.mem.eql(u8, name, "deshape.block") or std.mem.eql(u8, name, "deshape.cell")) return 1;
    if (std.mem.eql(u8, name, "base10") or std.mem.eql(u8, name, "antibase10")) return 1;
    if (std.mem.eql(u8, name, "ints") or std.mem.eql(u8, name, "ints2d") or std.mem.eql(u8, name, "nats") or std.mem.eql(u8, name, "nats2d") or std.mem.eql(u8, name, "digits") or std.mem.eql(u8, name, "digits2d")) return 1;
    if (std.mem.eql(u8, name, "Find") or std.mem.eql(u8, name, "Assert") or std.mem.eql(u8, name, "Diskcache") or std.mem.eql(u8, name, "MapFold") or std.mem.eql(u8, name, "MapScan") or std.mem.eql(u8, name, "Each") or std.mem.eql(u8, name, "Flatmap") or std.mem.eql(u8, name, "Flatmap.tuple") or std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "iota") or std.mem.eql(u8, name, "Reduce") or std.mem.eql(u8, name, "Partials") or std.mem.eql(u8, name, "floor") or std.mem.eql(u8, name, "abs") or std.mem.eql(u8, name, "absolute value") or std.mem.eql(u8, name, "sq") or std.mem.eql(u8, name, "parse") or std.mem.eql(u8, name, "to_string") or std.mem.eql(u8, name, "uncons") or std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "identity")) return 1;
    const dyadic = std.StaticStringMap(void).initComptime(.{
        .{ "kite", {} },             .{ "kestrel", {} },      .{ "Uny", {} },            .{ "less_eq", {} },         .{ "greater_eq", {} },
        .{ "Accumulate", {} },       .{ "Transform", {} },    .{ "Monadicfold", {} }, .{ "Scan", {} },         .{ "Scan.exclusive", {} }, .{ "Partition", {} },       .{ "Split", {} },
        .{ "Repeat", {} },           .{ "Repeat.check", {} }, .{ "Tuples", {} },         .{ "TuplesWith", {} },      .{ "Stencil", {} },  .{ "Overlap", {} },
        .{ "Table", {} },            .{ "Rows", {} },         .{ "Flip", {} },           .{ "Focus", {} },           .{ "Join", {} },
        .{ "Switchuiua", {} },       .{ "Sort.with", {} },    .{ "Unc", {} },            .{ "Unj", {} },             .{ "MapAccum", {} }, .{ "Paths", {} }, .{ "Path", {} },
        .{ "Print", {} },
        .{ "ApplyUnder", {} },       .{ "Mapaccum", {} },     .{ "add", {} },            .{ "mul", {} },             .{ "multiply", {} },
        .{ "sub", {} },              .{ "subtract", {} },     .{ "and", {} },            .{ "or", {} },              .{ "div", {} },
        .{ "divide", {} },           .{ "mod", {} },          .{ "modulo", {} },         .{ "equals", {} },          .{ "not_eq", {} },
        .{ "max", {} },              .{ "maximum", {} },      .{ "min", {} },            .{ "less", {} },            .{ "less than", {} },
        .{ "greater", {} },          .{ "greater than", {} }, .{ ">", {} },              .{ "pick", {} },            .{ "print", {} },
        .{ "slice", {} },            .{ "index", {} },        .{ "range", {} },          .{ "range_inclusive", {} }, .{ "in.closed", {} },
        .{ "tuple", {} },            .{ "reshape", {} },      .{ "fill", {} },           .{ "full", {} },            .{ "base", {} },
        .{ "join", {} },             .{ "couple", {} },       .{ "distance", {} },       .{ "quadrance", {} },       .{ "tally", {} },
        .{ "stride", {} },           .{ "stride.vec", {} },   .{ "count", {} },          .{ "take", {} },            .{ "drop", {} },
        .{ "adjoin", {} },           .{ "indexin", {} },      .{ "memberof", {} },       .{ "select", {} },          .{ "split", {} },
        .{ "split.first", {} },      .{ "antisplit", {} },    .{ "keep", {} },           .{ "antibase", {} },        .{ "regex.ismatch", {} },
        .{ "regex.all", {} },        .{ "regex.first", {} },  .{ "convolve.same", {} },  .{ "convolve.valid", {} },  .{ "convolve.full", {} },
        .{ "cartesian_pow", {} },    .{ "compare", {} },      .{ "case", {} },            .{ "power", {} },
        .{ "log", {} },              .{ "replace", {} },      .{ "unsqueeze", {} },      .{ "fixrank", {} },         .{ "antiformat", {} },
        .{ "antiformat.empty", {} }, .{ "format", {} },        .{ "rotate", {} },          .{ "transpose", {} },
        .{ "tile", {} },             .{ "difference", {} },
    });
    if (dyadic.has(name)) return 2;
    // Every registered product variant takes two arrays.
    if (@import("builtins/products.zig").lookup(name) != null) return 2;
    return null;
}

pub fn requireArity(name: []const u8) !usize {
    return arity(name) orelse {
        std.debug.print("MissingPrimitiveArity: primitive '{s}' has no entry in the arity table.\n", .{name});
        return error.MissingPrimitiveArity;
    };
}
// ASCII names snapshotted from uiua/site/primitives.json.
pub const names = [_][]const u8{
    "&ap",
    "&apngs",
    "&args",
    "&asr",
    "&ast",
    "&camcap",
    "&camlist",
    "&cd",
    "&cl",
    "&clip",
    "&ep",
    "&epf",
    "&exit",
    "&fc",
    "&fde",
    "&fe",
    "&fetch",
    "&ffi",
    "&fif",
    "&fld",
    "&fmd",
    "&fo",
    "&frab",
    "&fras",
    "&ftr",
    "&fwa",
    "&gifs",
    "&ims",
    "&invk",
    "&malloc",
    "&memcpy",
    "&memfree",
    "&memset",
    "&p",
    "&pf",
    "&raw",
    "&rb",
    "&rl",
    "&rs",
    "&ru",
    "&runc",
    "&runi",
    "&runs",
    "&s",
    "&sc",
    "&seek",
    "&sl",
    "&tcpa",
    "&tcpaddr",
    "&tcpc",
    "&tcpl",
    "&tcpsnb",
    "&tcpsrt",
    "&tcpswt",
    "&tlsc",
    "&tlsl",
    "&ts",
    "&udpb",
    "&udpr",
    "&udps",
    "&udpsml",
    "&var",
    "&w",
    "above",
    "absolute value",
    "add",
    "anti",
    "apng",
    "arch",
    "args",
    "assert",
    "atangent",
    "audio",
    "backward",
    "base",
    "below",
    "binary",
    "bits",
    "both",
    "box",
    "bracket",
    "by",
    "bytes",
    "case",
    "ceiling",
    "classify",
    "complex",
    "compress",
    "comptime",
    "content",
    "cos",
    "cosh",
    "couple",
    "compare",
    "csv",
    "datetime",
    "deduplicate",
    "derivative",
    "deshape",
    "dip",
    "divide",
    "dllext",
    "do",
    "drop",
    "dump",
    "duplicate",
    "each",
    "equals",
    "eta",
    "evert",
    "exeext",
    "exponential",
    "fall",
    "fft",
    "fill",
    "eye",
    "find",
    "first",
    "fix",
    "flip",
    "floor",
    "fold",
    "fork",
    "gap",
    "gen",
    "get",
    "gif",
    "graphemes",
    "greater or equal",
    "greater than",
    "group",
    "has",
    "hsv",
    "identity",
    "img",
    "indexin",
    "infinity",
    "inner product",
    "insert",
    "integral",
    "inventory",
    "join",
    "json",
    "keep",
    "last",
    "layout",
    "length",
    "less or equal",
    "less than",
    "map",
    "mask",
    "match",
    "maximum",
    "memberof",
    "memo",
    "minimum",
    "modulo",
    "multiply",
    "multivector",
    "negate",
    "noise",
    "not",
    "not equals",
    "now",
    "numprocs",
    "obverse",
    "occurrences",
    //"off",
    "oklch",
    //"on",
    "or",
    "orient",
    "os",
    "osfamily",
    "outer product",
    "parse",
    "literal_eval",
    "literal_eval.pad",
    "Partition",
    "Split",
    "path",
    "pathsep",
    "pattern",
    "pi",
    "pick",
    "slice",
    "pool",
    "uncons",
    "power",
    "pretty",
    "print",
    "quote",
    "random",
    "range",
    "reach",
    "reciprocal",
    "recur",
    "recv",
    "reduce",
    "regex",
    "remove",
    "repeat",
    "repr",
    "rerank",
    "reshape",
    "reverse",
    "rise",
    "rotate",
    "round",
    "rows",
    "Rows",
    "Each",
    "Each.fill",
    "Flatmap",
    "Flatmap.tuple",
    "Table",
    "Flip",
    "Focus",
    "Join",
    "Switchuiua",
    "Switch",
    "Where",
    "Piecewise",
    "Sort.with",
    "Unc",
    "Unj",
    "Uny",
    "Scan",
    "Partials",
    "Reduce",
    "Overlap",
    "Accumulate",
    "Transform",
    "Monadicfold",
    "Recurse",
    "Recurse1",
    "Fanout",
    "Match",
    "MapAccum",
    "Paths",
    "Path",
    "Mapaccum",
    "InnerProduct",
    "MapScan",
    "MapFold",
    "Find",
    "Diskcache",
    "Assert",
    "Print",
    "Repeat",
    "Repeat.check",
    "Stencil",
    "Tuples",
    "TuplesWith",
    "select",
    "second",
    "self",
    "send",
    "shape",
    "sign",
    "sine",
    "sinh",
    "sort",
    "spawn",
    "sqrt",
    "stencil",
    "subtract",
    "switch",
    "table",
    "take",
    "tan",
    "tanh",
    "tau",
    "tile",
    "timezone",
    "transpose",
    "try",
    "tryrecv",
    "tuples",
    "type",
    "un",
    "ApplyUnder",
    "unique",
    "utf8",
    "validate",
    "voxels",
    "wait",
    "where",
    "windows",
    "with",
    "xlsx",
};
pub fn known(name: []const u8) bool {
    if (debugFormats(name) != null) return true;
    if (dumpFormat(name) != null) return true;
    if (std.mem.eql(u8, name, "pad") or std.mem.eql(u8, name, "reshape.fill") or std.mem.eql(u8, name, "pickor") or std.mem.eql(u8, name, "rotate.fill")) return true;
    if (lookup(name) != null) return true;
    for (names) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}
// Register public builtin implementations through comptime reflection.
pub fn lookup(name: []const u8) ?Function {
    @setEvalBranchQuota(2000);
    if (std.mem.eql(u8, name, "index")) return &index;
    if (std.mem.eql(u8, name, "rotate")) return &@import("builtins/rotate.zig").rotate;
    if (std.mem.eql(u8, name, "tile")) return &@import("builtins/tile.zig").tile;
    if (@import("builtins/products.zig").lookup(name)) |function| return function;
    if (std.mem.eql(u8, name, "shape")) return &@import("builtins/axis_monomorphic.zig").arrayShape;
    if (std.mem.startsWith(u8, name, "convolve.")) {
        inline for (comptime std.meta.declarations(@import("builtins/convolve_builtins.zig"))) |decl| {
            if (std.mem.eql(u8, name[9..], decl)) return &@field(@import("builtins/convolve_builtins.zig"), decl);
        }
        return null;
    }
    if (std.mem.startsWith(u8, name, "regex.")) {
        inline for (comptime std.meta.declarations(@import("builtins/regex_builtins.zig"))) |decl| {
            if (std.mem.eql(u8, name[6..], decl)) return &@field(@import("builtins/regex_builtins.zig"), decl);
        }
        return null;
    }
    const pervasives = @import("builtins/pervasives.zig");
    const axis_polymorphic = @import("builtins/axis_polymorphic.zig");
    const axis_monomorphic = @import("builtins/axis_monomorphic.zig");
    inline for (.{ pervasives, axis_polymorphic, axis_monomorphic }) |implementations| {
        inline for (comptime std.meta.declarations(implementations)) |decl| {
            // `*Components` take an extra component rank and are reached through `.component` syntax.
            if (comptime std.mem.endsWith(u8, decl, "Components") or std.mem.eql(u8, decl, "arrayShape") or std.mem.eql(u8, decl, "extractNumbers") or std.mem.eql(u8, decl, "reshapeFill") or std.mem.eql(u8, decl, "broadcastZip") or std.mem.eql(u8, decl, "permutationAxes")) continue;
            if (std.mem.eql(u8, name, decl)) return &@field(implementations, decl);
        }
    }
    if (std.mem.eql(u8, name, "less than")) return &pervasives.less;
    if (std.mem.eql(u8, name, "greater than") or std.mem.eql(u8, name, ">")) return &pervasives.greater;
    if (std.mem.eql(u8, name, "maximum")) return &pervasives.max;
    if (std.mem.eql(u8, name, "absolute value")) return &pervasives.abs;
    if (std.mem.eql(u8, name, "divide")) return &pervasives.div;
    if (std.mem.eql(u8, name, "identity")) return &axis_monomorphic.id;
    if (std.mem.eql(u8, name, "multiply")) return &pervasives.mul;
    if (std.mem.eql(u8, name, "subtract")) return &pervasives.sub;
    if (std.mem.eql(u8, name, "modulo")) return &pervasives.mod;
    return null;
}

/// Like pick, with the indices first and source second.
fn index(a: std.mem.Allocator, indices: Value, source: Value) !Value {
    return @import("builtins/axis_monomorphic.zig").pick(a, source, indices);
}
