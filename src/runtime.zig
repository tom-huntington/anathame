const hofs = @import("builtins/hofs.zig");
const std = @import("std");
const ReservedBumpAllocator = @import("reserved_bump_allocator.zig").ReservedBumpAllocator;
/// The value of the `:` literal: in an index, it selects the whole axis.
/// A NaN whose payload differs from `null`'s.
pub const slice: f64 = @bitCast(@as(u64, 0x7FF8_0000_0000_003A));
pub fn isSlice(n: f64) bool {
    return @as(u64, @bitCast(n)) == @as(u64, @bitCast(slice));
}
pub const Value = struct { data: []const f64 = &.{}, shape: []const usize = &.{}, tuple: ?[]const Value = null };
/// Report the values at the point a shape constraint fails.
pub fn shapeMismatch(context: []const u8, values: []const Value) error{ShapeMismatch} {
    return shapeMismatchIndexed(context, values, null);
}

/// Report original value indices when comparing selected rows or results.
pub fn shapeMismatchIndexed(context: []const u8, values: []const Value, indices: ?[]const usize) error{ShapeMismatch} {
    std.debug.print("ShapeMismatch in {s}\n", .{context});
    for (values, 0..) |value, i| {
        std.debug.print("  value {d}: ", .{if (indices) |items| items[i] else i});
        printDiagnosticValue(value);
        std.debug.print("\n", .{});
    }
    return error.ShapeMismatch;
}

/// Report the value a tuple was given where an array was expected.
pub fn expectedArray(context: []const u8, value: Value) error{ExpectedArray} {
    std.debug.print("ExpectedArray in {s}, got: ", .{context});
    printDiagnosticValue(value);
    std.debug.print("\n", .{});
    return error.ExpectedArray;
}

/// Report missing function operands separately from value argument arity.
pub fn combinatorFunctionArguments(name: []const u8, expected: usize, actual: usize) error{ExpectedFunction} {
    std.debug.print("ExpectedFunction: combinator |{s} expected {d} function arguments, got {d}.\n", .{ name, expected, actual });
    return error.ExpectedFunction;
}

pub fn printDiagnosticValue(value: Value) void {
    if (value.tuple) |items| {
        std.debug.print("tuple (", .{});
        for (items, 0..) |item, i| {
            if (i != 0) std.debug.print(", ", .{});
            printDiagnosticValue(item);
        }
        std.debug.print(")", .{});
    } else {
        std.debug.print("shape {any}, data {any}", .{ value.shape, value.data });
    }
}

/// The first assembled result is the reference for subsequent result shapes.
pub fn firstResult(data: []const f64, shape: []const usize) Value {
    var width: usize = 1;
    for (shape) |dimension| width *= dimension;
    return .{ .data = data[0..@min(width, data.len)], .shape = shape };
}

pub fn expect_output(a: std.mem.Allocator, code: []const u8, input: anytype, expected: anytype) !void {
    var memory = try ReservedBumpAllocator.init(2 * 1024 * 1024 * 1024);
    defer memory.deinit();
    const source: ?[]const u8 = if (comptime @typeInfo(@TypeOf(input)) == .@"struct") blk: {
        var arguments: [input.len][]const u8 = undefined;
        inline for (input, 0..) |argument, i| arguments[i] = argument;
        break :blk if (arguments.len == 0) null else try std.mem.join(a, "\n; ", &arguments);
    } else try a.dupe(u8, @as([]const u8, input));
    defer if (source) |text| a.free(text);
    const actual = try evaluate(&memory, code, source);
    try expectOutput(a, actual, expected);
}

pub fn expectOutput(a: std.mem.Allocator, actual: []const Value, expected: anytype) !void {
    const source = if (comptime @typeInfo(@TypeOf(expected)) == .@"struct") blk: {
        var parts: [expected.len][]const u8 = undefined;
        inline for (expected, 0..) |part, i| parts[i] = part;
        break :blk try std.mem.join(a, "\n; ", &parts);
    } else @as([]const u8, expected);
    var mismatch = false;
    errdefer if (mismatch) {
        var output = std.Io.Writer.Allocating.init(a);
        defer output.deinit();
        for (actual, 0..) |value, i| {
            if (i > 0) output.writer.writeAll("\n; ") catch break;
            writeValueAlloc(a, &output.writer, value) catch break;
        }
        std.debug.print("expected:\n{s}\nactual:\n{s}\n", .{ source, output.written() });
    };
    const instructions = try @import("parser.zig").parse(a, source);
    if (instructions.len != actual.len) {
        mismatch = true;
        return error.OutputMismatch;
    }
    for (instructions, actual) |instruction, value| {
        const want = switch (instruction) {
            .literal => |literal| literal,
            else => return error.ExpectedLiteral,
        };
        if (want.tuple != null or value.tuple != null) return error.ExpectedArray;
        if (!std.mem.eql(usize, want.shape, value.shape) or !std.mem.eql(f64, want.data, value.data)) {
            mismatch = true;
            return error.OutputMismatch;
        }
    }
}

/// Composition defaults to B; explicit N, s, and sig retain the scope's x.
/// Parsing allocations and returned values live until memory is reset or deinitialized.
pub fn evaluate(memory: *ReservedBumpAllocator, code: []const u8, input: ?[]const u8) ![]const Value {
    defer {
        memory.bindings.deinit(memory.allocator());
        memory.bindings = .empty;
    }
    const a = memory.allocator();
    const program = try @import("parser.zig").parseProgram(a, code);
    const arity = program.scope.arity;
    const arguments = if (input) |source| blk: {
        const parsed = try @import("parser.zig").parse(a, source);
        const values = try a.alloc(Value, parsed.len);
        for (parsed, values) |instruction, *value| value.* = switch (instruction) {
            .literal => |literal| literal,
            else => {
                std.debug.print("InvalidInput: program arguments must be literals, got: {s}\n", .{source});
                return error.InvalidInput;
            },
        };
        break :blk values;
    } else program.scope.default_arguments orelse return error.WrongNumberOfArguments;
    if (arguments.len > arity) return error.WrongNumberOfArguments;
    const defaults = program.scope.default_arguments;
    if (arguments.len < arity and defaults == null) return error.WrongNumberOfArguments;
    const x = if (arguments.len > 0) arguments[0] else defaults.?[0];
    const y = if (arity == 1) x else if (arguments.len > 1) arguments[1] else defaults.?[1];
    const result = try callScope(memory, program.scope, x, y);
    return if (result.tuple) |tuple| tuple else a.dupe(Value, &.{result});
}

pub fn evaluateScope(memory: *ReservedBumpAllocator, instructions: []const @import("parser.zig").Instruction, x: Value, y: Value) anyerror!Value {
    return evaluateScopeImpl(memory, instructions, x, y, true);
}

fn evaluateScopeImpl(memory: *ReservedBumpAllocator, instructions: []const @import("parser.zig").Instruction, x: Value, y: Value, capture_yeilds: bool) anyerror!Value {
    // The monadic combinators lead their dyadic body: w(f) = x -> f(x, x), c(f) = x y -> f(y, x).
    if (instructions.len > 0 and instructions[0] == .combinator) switch (instructions[0].combinator.kind) {
        .w => return evaluateScopeImpl(memory, instructions[1..], x, x, capture_yeilds),
        .c => return evaluateScopeImpl(memory, instructions[1..], y, x, capture_yeilds),
        else => {},
    };
    var result = y;
    const scope_checkpoint = memory.checkpoint();
    var checkpoint = scope_checkpoint;
    var yeilds: std.ArrayList(Value) = .empty;
    var retain_x = false;
    var reverse_arguments = false;
    var retain_y = false;
    var first_function = true;
    var skip: usize = 0;
    // D transforms only the right input, so do not evaluate its prefix on x.
    var start: usize = 0;
    for (instructions, 0..) |instruction, index| {
        if (instruction == .combinator and instruction.combinator.kind == .d) start = index;
    }
    if (start > 0) {
        // D changes the prefix's inputs. Yeild still captures the prefix as
        // it would run on the original inputs with the suffix removed.
        if (capture_yeilds) {
            for (instructions[0 .. start + 1], 0..) |instruction, index| {
                if (instruction != .combinator or !instruction.combinator.yeild) continue;
                const prefix = try evaluateScopeImpl(memory, instructions[0..index], x, y, false);
                try yeilds.append(memory.allocator(), prefix);
            }
            checkpoint = memory.checkpoint();
        }
        result = try evaluateScopeImpl(memory, instructions[0..start], y, y, false);
        first_function = false;
    }
    for (instructions[start..], start..) |instruction, index| {
        if (skip > 0) {
            skip -= 1;
            continue;
        }
        if (instruction == .combinator and instruction.combinator.yeild and capture_yeilds and (start == 0 or index > start)) {
            try yeilds.append(memory.allocator(), result);
            checkpoint = memory.checkpoint();
        }
        if (instruction == .combinator and switch (instruction.combinator.kind) {
            .d2, .phi1, .x, .chi => true,
            else => false,
        }) {
            if (index == 0 or index + 2 >= instructions.len) return combinatorFunctionArguments(@tagName(instruction.combinator.kind), 3, @as(usize, @intFromBool(index > 0)) + @min(2, instructions.len - index - 1));
            const branch = instructions[index + 1];
            const combine = instructions[index + 2];
            // d2, chi: h(f(..), g(y)); phi1, x: h(f(..), g(x, y)). The prefix f
            // has already been applied to x (monadic) or x y (dyadic).
            const branch_arity: usize = if (instruction.combinator.kind == .d2 or instruction.combinator.kind == .chi) 1 else 2;
            if (functionArity(branch) != branch_arity or functionArity(combine) != 2) return error.WrongNumberOfArguments;
            const right = try evaluateScope(memory, &.{branch}, if (branch_arity == 1) y else x, y);
            const temporary = try evaluateScope(memory, &.{combine}, result, right);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            skip = 2;
            first_function = false;
            retain_x = false;
            retain_y = false;
            reverse_arguments = false;
            continue;
        }
        if (instruction == .combinator and instruction.combinator.kind == .psi) {
            if (index == 0 or index + 1 == instructions.len) return combinatorFunctionArguments("psi", 2, @as(usize, @intFromBool(index > 0)) + @min(1, instructions.len - index - 1));
            const function = instructions[index + 1];
            if (functionArity(function) != 2) return error.WrongNumberOfArguments;
            const right = try evaluateScopeImpl(memory, instructions[0..index], y, y, false);
            const temporary = try evaluateScope(memory, &.{function}, result, right);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            skip = 1;
            first_function = false;
            retain_x = false;
            reverse_arguments = false;
            continue;
        }
        if (instruction == .combinator and instruction.combinator.kind == .phi) {
            const remaining = instructions[index + 1 ..];
            if (remaining.len < 2) return combinatorFunctionArguments("phi", 3, 1 + remaining.len);
            if (functionArity(remaining[0]) != 1 or functionArity(remaining[1]) != 2) return error.WrongNumberOfArguments;
            // phi only occurs in monadic scopes (checked at parse time), so y is x.
            const branch = try evaluateScope(memory, remaining[0..1], y, y);
            skip = 2;
            const temporary = try evaluateScope(memory, remaining[1..2], result, branch);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            reverse_arguments = false;
            continue;
        }
        if (instruction == .combinator) {
            const kind = instruction.combinator.kind;
            retain_x = kind != .b;
            reverse_arguments = kind == .s or kind == .n or kind == .d;
            retain_y = kind == .nu or kind == .delta;
            continue;
        }
        const first_argument = if (first_function or reverse_arguments) x else result;
        const second_argument = if (first_function or retain_y) y else if (reverse_arguments) result else if (retain_x) x else result;
        reverse_arguments = false;
        retain_y = false;
        if (instruction == .aggregate or instruction == .literal or instruction == .variable or instruction == .expression or instruction == .dynamic_applied or instruction == .triadic_applied) {
            const temporary = switch (instruction) {
                .aggregate => |aggregate| blk: {
                    const a = memory.allocator();
                    const values = try a.alloc(Value, aggregate.items.len);
                    for (aggregate.items, values) |item, *value| value.* = try evaluateScope(memory, &.{item}, first_argument, second_argument);
                    if (aggregate.tuple) break :blk Value{ .tuple = values };
                    var data: std.ArrayList(f64) = .empty;
                    const child_shape: []const usize = if (values.len == 0) &.{} else values[0].shape;
                    for (values) |value| {
                        if (value.tuple != null) return error.ExpectedArray;
                        if (!std.mem.eql(usize, child_shape, value.shape)) return error.RaggedArray;
                        try data.appendSlice(a, value.data);
                    }
                    const shape = try a.alloc(usize, child_shape.len + 1);
                    shape[0] = values.len;
                    @memcpy(shape[1..], child_shape);
                    break :blk Value{ .data = try data.toOwnedSlice(a), .shape = shape };
                },
                .literal => |value| value,
                .variable => |name| memory.bindings.get(name) orelse return error.UnboundVariable,
                .expression => |expression| blk: {
                    var args: [2]Value = undefined;
                    for (expression.arguments, 0..) |arg, i| args[i] = try evaluateScope(memory, &.{arg}, first_argument, second_argument);
                    break :blk try evaluateScope(memory, expression.body, args[0], args[expression.arguments.len - 1]);
                },
                .dynamic_applied => |application| blk: {
                    const arg = try evaluateScope(memory, &.{application.argument.*}, first_argument, second_argument);
                    break :blk try evaluateScope(memory, &.{application.function.*}, first_argument, arg);
                },
                .triadic_applied => |application| blk: {
                    const arg = try evaluateScope(memory, &.{application.argument.*}, first_argument, second_argument);
                    const arguments: [3]Value = if (application.leading) .{ arg, first_argument, second_argument } else .{ first_argument, second_argument, arg };
                    break :blk try callTriadic(memory, application.function.scope, arguments);
                },
                else => unreachable,
            };
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .component) {
            const temporary = componentOperation(memory, instruction.component, first_argument, second_argument) catch |err| {
                if (err == error.InvalidAxis) reportInvalidAxis(instruction.component, first_argument, second_argument);
                return err;
            };
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .superposition) {
            const temporary = try hofs.superposition(memory, instruction.superposition, first_argument, second_argument);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .unc or instruction == .unj or instruction == .uny) {
            const temporary = try uncOperation(memory, instruction, first_argument, 0);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .diskcache) {
            const temporary = try @import("builtins/diskcache.zig").call(memory, instruction.diskcache, first_argument, second_argument);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .print) {
            try @import("logging.zig").printArguments(memory.allocator(), instruction.print.message, null, .strings, null);
            const temporary = try evaluateScope(memory, &.{instruction.print.function.*}, first_argument, second_argument);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .assert) {
            const condition = try evaluateScope(memory, &.{instruction.assert.*}, first_argument, second_argument);
            const holds = condition.tuple == null and for (condition.data) |element| {
                if (element == 0) break false;
            } else true;
            if (!holds) {
                std.debug.print("Assert failed\n", .{});
                try @import("logging.zig").printArguments(memory.allocator(), first_argument, null, .numbers, "input:\n");
                try @import("logging.zig").printArguments(memory.allocator(), condition, null, .numbers, "condition:\n");
                return error.AssertionFailed;
            }
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, first_argument);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .dump) {
            const projected = try evaluateScope(memory, &.{instruction.dump.function.*}, first_argument, second_argument);
            try @import("logging.zig").printFormatted(memory.allocator(), projected, null, instruction.dump.format, instruction.dump.format, null);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, first_argument);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .debug) {
            const debug = instruction.debug;
            const logging = @import("logging.zig");
            const dyadic = functionArity(debug.function.*) == 2;
            try logging.printFormatted(memory.allocator(), first_argument, if (dyadic) second_argument else null, debug.x, debug.y, if (dyadic) null else "input:\n");
            const temporary = try evaluateScope(memory, &.{debug.function.*}, first_argument, second_argument);
            try logging.printFormatted(memory.allocator(), temporary, null, debug.o, debug.o, "result:\n");
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .fanout) {
            const temporary = try hofs.fanout(memory, first_argument, instruction.fanout);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .join) {
            const temporary = try evaluateScope(memory, &.{instruction.join.*}, first_argument, first_argument);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .flip) {
            const temporary = try evaluateScope(memory, &.{instruction.flip.*}, second_argument, first_argument);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .focus) {
            const temporary = try hofs.focus(memory, first_argument, second_argument, instruction.focus);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .switch_fn) {
            const temporary = try hofs.switchValue(memory, first_argument, second_argument, instruction.switch_fn);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .switch_list) {
            const temporary = try hofs.switchList(memory, first_argument, second_argument, instruction.switch_list);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .where) {
            const temporary = try hofs.where(memory, first_argument, second_argument, instruction.where, null);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .piecewise) {
            const temporary = try hofs.piecewise(memory, first_argument, second_argument, instruction.piecewise);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .match) {
            const temporary = try hofs.match(memory, first_argument, instruction.match);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .recurse) {
            const temporary = try hofs.recurse(memory, first_argument, instruction.recurse);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .shortest_path) {
            const temporary = try hofs.shortestPath(memory, first_argument, second_argument, instruction.shortest_path);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .map_accum) {
            const temporary = try hofs.mapAccum(memory, first_argument, second_argument, instruction.map_accum);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .repeat) {
            const temporary = try hofs.repeat(memory, first_argument, second_argument, instruction.repeat);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .under) {
            const under = instruction.under;
            const transformed_x = try evaluateScope(memory, &.{under.transform.*}, first_argument, .{});
            const transformed_y = if (functionArity(under.function.*) == 2)
                try evaluateScope(memory, &.{under.transform.*}, second_argument, .{})
            else
                Value{};
            const modified = try evaluateScope(memory, &.{under.function.*}, transformed_x, transformed_y);
            const temporary = try evaluateScope(memory, &.{under.inverse.*}, modified, .{});
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .sort_with) {
            const temporary = try hofs.sortWith(memory, first_argument, instruction.sort_with);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .find) {
            const temporary = try hofs.find(memory, first_argument, instruction.find, 0);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .map_scan or instruction == .map_fold) {
            const temporary = try hofs.mapScan(memory, first_argument, instruction, 0);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .split) {
            const temporary = try hofs.splitMap(memory, first_argument, second_argument, instruction.split);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .partition) {
            const temporary = try hofs.partition(memory, first_argument, second_argument, instruction.partition);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .monadic_fold) {
            const temporary = try hofs.monadicFold(memory, first_argument, second_argument, instruction.monadic_fold);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .reduce or instruction == .fold or instruction == .stencil or instruction == .overlap) {
            const temporary = if (instruction == .reduce)
                try hofs.reduce(memory, first_argument, null, instruction.reduce, false)
            else if (instruction == .overlap)
                try hofs.overlap(memory, first_argument, second_argument, instruction.overlap)
            else if (instruction == .fold)
                try hofs.reduce(memory, first_argument, second_argument, instruction.fold.function, instruction.fold.transform)
            else
                try hofs.stencil(memory, first_argument, second_argument, instruction.stencil);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .scan or instruction == .partials or instruction == .rows or instruction == .table or instruction == .each or instruction == .each_fill or instruction == .flatmap) {
            const temporary = if (instruction == .each)
                try hofs.each(memory, first_argument, instruction.each, null, 0)
            else if (instruction == .flatmap)
                try hofs.flatmap(memory, first_argument, instruction.flatmap.function, instruction.flatmap.tuple)
            else if (instruction == .each_fill)
                try hofs.each(memory, first_argument, instruction.each_fill, second_argument, 0)
            else if (instruction == .rows)
                try hofs.rows(memory, first_argument, second_argument, instruction.rows)
            else if (instruction == .table)
                try hofs.table(memory, first_argument, second_argument, instruction.table, .{ .rank = 0 }, .{ .rank = 0 })
            else if (instruction == .partials)
                try hofs.scan(memory, first_argument, null, instruction.partials, false)
            else
                try hofs.scan(memory, first_argument, second_argument, instruction.scan.function, instruction.scan.exclusive);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .pad) {
            const fill = try evaluateScope(memory, &.{instruction.pad.*}, first_argument, second_argument);
            const temporary = try @import("builtins/pad.zig").pad(memory.allocator(), first_argument, second_argument, fill);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .reshape_fill) {
            const fill = try evaluateScope(memory, &.{instruction.reshape_fill.*}, first_argument, second_argument);
            if (fill.tuple != null or fill.shape.len != 0 or fill.data.len != 1) return error.InvalidInput;
            const temporary = try @import("builtins/axis_monomorphic.zig").reshapeFill(memory.allocator(), first_argument, second_argument, fill.data[0]);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .rotate_fill) {
            const fill = try evaluateScope(memory, &.{instruction.rotate_fill.*}, first_argument, second_argument);
            const temporary = try @import("builtins/rotate.zig").rotateFill(memory.allocator(), first_argument, second_argument, fill);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .pick_or) {
            const fallback = try evaluateScope(memory, &.{instruction.pick_or.*}, first_argument, second_argument);
            const temporary = @import("builtins/axis_monomorphic.zig").pick(memory.allocator(), first_argument, second_argument) catch |err| switch (err) {
                error.IndexOutOfBounds => fallback,
                else => return err,
            };
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .applied or instruction == .tuples) {
            const temporary = if (instruction == .applied)
                try evaluateScope(memory, &.{instruction.applied.function.*}, first_argument, instruction.applied.argument)
            else
                try hofs.tuples(memory, first_argument, second_argument, instruction.tuples, 0);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        if (instruction == .scope) {
            const defaults = instruction.scope.default_arguments;
            const first = if (defaults) |args| args[0] else first_argument;
            const second = if (instruction.scope.arity == 1) first else if (defaults) |args| args[1] else second_argument;
            const temporary = try callScope(memory, instruction.scope, first, second);
            result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
            first_function = false;
            retain_x = false;
            continue;
        }
        const name = switch (instruction) {
            .primitive => |name| name,
            .partial => |partial| partial.name,
            else => return error.ExpectedFunction,
        };
        const function = @import("primitives.zig").lookup(name) orelse {
            std.debug.print("Unimplemented primitive: {s}\n", .{name});
            return error.UnimplementedPrimitive;
        };
        const right_argument = if (instruction == .partial) instruction.partial.argument else second_argument;
        const temporary = function(memory.allocator(), first_argument, right_argument) catch |err| {
            if (err == error.InvalidInput) {
                std.debug.print("InvalidInput in {s}\n  x: ", .{name});
                printDiagnosticValue(first_argument);
                // Monadic primitives receive x again as y; only show y when it is a real operand.
                if (instruction == .partial or @import("primitives.zig").arity(name) != 1) {
                    std.debug.print("\n  y: ", .{});
                    printDiagnosticValue(right_argument);
                }
                std.debug.print("\n", .{});
            }
            return err;
        };
        result = try @import("memory.zig").ReturnImpl(memory, checkpoint, temporary);
        first_function = false;
        retain_x = false;
    }
    if (yeilds.items.len == 0) return result;
    var remaining = yeilds.items.len;
    while (remaining > 0) {
        remaining -= 1;
        result = .{ .tuple = try memory.allocator().dupe(Value, &.{ yeilds.items[remaining], result }) };
    }
    return @import("memory.zig").ReturnImpl(memory, scope_checkpoint, result);
}

pub fn evaluateConstant(a: std.mem.Allocator, instruction: @import("parser.zig").Instruction) !Value {
    if (instruction != .scope or instruction.scope.default_arguments == null) return error.ExpectedLiteral;
    const argument = instruction.scope.default_arguments.?[0];
    if (ReservedBumpAllocator.fromAllocator(a)) |memory| {
        return evaluateScope(memory, &.{instruction}, argument, argument);
    }
    var memory = try ReservedBumpAllocator.init(2 * 1024 * 1024 * 1024);
    defer memory.deinit();
    defer memory.bindings.deinit(memory.allocator());
    return cloneValue(a, try evaluateScope(&memory, &.{instruction}, argument, argument));
}

fn cloneValue(a: std.mem.Allocator, value: Value) anyerror!Value {
    if (value.tuple) |tuple| {
        const items = try a.alloc(Value, tuple.len);
        for (items, tuple) |*item, original| item.* = try cloneValue(a, original);
        return .{ .tuple = items };
    }
    return .{ .data = try a.dupe(f64, value.data), .shape = try a.dupe(usize, value.shape) };
}

pub fn functionArity(instruction: @import("parser.zig").Instruction) ?usize {
    return switch (instruction) {
        .component => |c| functionArity(c.function.*),
        .primitive => |name| @import("primitives.zig").arity(name),
        .pad, .reshape_fill, .pick_or, .rotate_fill, .each_fill => 2,
        .partial, .applied, .dynamic_applied => 1,
        .debug => |debug| functionArity(debug.function.*),
        .assert => 1,
        .dump => 1,
        .print => |p| functionArity(p.function.*),
        .diskcache => |d| functionArity(d.function.*),
        .under => |u| functionArity(u.function.*),
        .tuples => 2,
        .scope => |scope| scope.arity,
        .repeat => |r| if (r.second != null or r.count == null) 2 else functionArity(r.first.*),
        .split, .partition, .overlap, .table, .flip, .focus, .triadic_applied, .map_accum, .switch_fn, .scan, .fold, .monadic_fold => 2,
        .recurse, .find, .map_fold, .map_scan, .partials, .reduce, .unc, .unj, .uny, .join, .sort_with, .each, .flatmap, .fanout, .match => 1,
        .switch_list => |s| s.arity,
        .where => |s| s.arity,
        .piecewise => 2,
        .shortest_path => |p| @max(functionArity(p.neighbors.*) orelse 1, functionArity(p.goal.*) orelse 1, if (p.heuristic) |h| functionArity(h.*) orelse 1 else 1),
        .rows => |function| functionArity(function.*),
        .stencil => 2,
        .superposition => |p| if (p.branches[0].len == 1) functionArity(p.branches[0][0]) else null,
        else => null,
    };
}

pub fn writeValue(w: *std.Io.Writer, value: Value) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    var memory = ReservedBumpAllocator.init(64 * 1024 * 1024) catch return error.OutOfMemory;
    defer memory.deinit();
    return writeValueAlloc(memory.allocator(), w, value);
}

pub fn writeValueAlloc(a: std.mem.Allocator, w: *std.Io.Writer, value: Value) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    return @import("display.zig").write(a, w, value);
}

// Scope bindings and pattern views precede the body's checkpoint. Nested calls
// use their own table so resizing cannot leave a parent pointing into a dead frame.
fn callScope(memory: *ReservedBumpAllocator, scope: @FieldType(@import("parser.zig").Instruction, "scope"), first: Value, second: Value) anyerror!Value {
    if (scope.arity == 3) return error.WrongNumberOfArguments;
    if (scope.parameters.len == 0) return evaluateScope(memory, scope.instructions, first, second);
    // `\lambda` binds its parameter to the second argument and applies its body to the first.
    const x = if (scope.bind_second) second else first;
    const y = if (scope.bind_second) first else second;
    return callWithParameters(memory, scope, &.{ x, y }, if (scope.parameters.len < scope.arity) y else x, y);
}

// `lambda\\`, `\lambda\` and `\\lambda` bind their placeholder to one of three arguments and
// apply their dyadic body to the other two, in order.
fn callTriadic(memory: *ReservedBumpAllocator, scope: @FieldType(@import("parser.zig").Instruction, "scope"), arguments: [3]Value) anyerror!Value {
    var rest: [2]Value = undefined;
    var count: usize = 0;
    for (arguments, 0..) |argument, i| if (i != scope.triadic_index) {
        rest[count] = argument;
        count += 1;
    };
    return callWithParameters(memory, scope, &.{arguments[scope.triadic_index]}, rest[0], rest[1]);
}

// Bind the scope's parameters to `values` in a fresh binding table, then run its body on `first` and `second`.
fn callWithParameters(memory: *ReservedBumpAllocator, scope: @FieldType(@import("parser.zig").Instruction, "scope"), values: []const Value, first: Value, second: Value) anyerror!Value {
    const checkpoint = memory.checkpoint();
    const previous = memory.bindings;
    memory.bindings = .empty;
    defer memory.bindings = previous;
    errdefer memory.restore(checkpoint);
    const a = memory.allocator();
    var entries = previous.iterator();
    while (entries.next()) |entry| try memory.bindings.put(a, entry.key_ptr.*, entry.value_ptr.*);
    for (scope.parameters, values[0..scope.parameters.len]) |parameter, value| try bindPattern(memory, a, parameter, value);
    const result = try evaluateScope(memory, scope.instructions, first, second);
    return @import("memory.zig").ReturnImpl(memory, checkpoint, result);
}

fn printPattern(pattern: @import("parser.zig").Pattern) void {
    switch (pattern) {
        .extractor => |extractor| {
            std.debug.print("<extractor>`", .{});
            printPattern(extractor.pattern.*);
        },
        .name => |name| std.debug.print("{s}", .{@import("parser.zig").displayName(name)}),
        .rest => |name| std.debug.print("*{s}", .{@import("parser.zig").displayName(name)}),
        .items => |items| {
            std.debug.print("[", .{});
            for (items, 0..) |item, i| {
                if (i > 0) std.debug.print(" ", .{});
                printPattern(item);
            }
            std.debug.print("]", .{});
        },
    }
}

fn bindPattern(memory: *ReservedBumpAllocator, a: std.mem.Allocator, pattern: @import("parser.zig").Pattern, value: Value) anyerror!void {
    switch (pattern) {
        .extractor => |extractor| {
            const transformed = try evaluateScope(memory, &.{extractor.function}, value, .{});
            try bindPattern(memory, a, extractor.pattern.*, transformed);
        },
        // The parser rejects shadowing; a name bound again here is a recursive call's own frame.
        .name, .rest => |name| try memory.bindings.put(a, name, value),
        .items => |items| {
            const count = if (value.tuple) |tuple| tuple.len else if (value.shape.len > 0) value.shape[0] else {
                std.debug.print("Pattern ", .{});
                printPattern(pattern);
                std.debug.print(" requires an array or tuple\n", .{});
                return shapeMismatch("array or tuple required for pattern", &.{value});
            };
            var rest_index: ?usize = null;
            for (items, 0..) |item, i| {
                if (item == .rest) {
                    if (rest_index != null) return error.InvalidSyntax;
                    rest_index = i;
                }
            }
            const required = items.len - @intFromBool(rest_index != null);
            if (if (rest_index != null) count < required else count != required) {
                std.debug.print("Pattern ", .{});
                printPattern(pattern);
                std.debug.print(" expects {d} items, received {d}\n", .{ items.len, count });
                return shapeMismatch(@src().fn_name, &.{value});
            }
            for (items, 0..) |item, i| {
                const index = if (rest_index != null and i > rest_index.?) count - (items.len - i) else i;
                const bound = if (item == .rest) blk: {
                    const end = count - (items.len - i - 1);
                    if (value.tuple) |tuple| break :blk Value{ .tuple = tuple[index..end] };
                    const shape = try a.dupe(usize, value.shape);
                    shape[0] = end - index;
                    var width: usize = 1;
                    for (value.shape[1..]) |dimension| width *= dimension;
                    break :blk Value{ .shape = shape, .data = value.data[index * width .. end * width] };
                } else if (value.tuple) |tuple| tuple[index] else try hofs.rowArgument(a, value, index);
                try bindPattern(memory, a, item, bound);
            }
        },
    }
}

/// Split the selected axis into two arguments, grouping items after the first or before the last.
/// Unc and Uny squeeze the split axis out of single items; Unj keeps it.
fn uncOperation(memory: *ReservedBumpAllocator, instruction: @import("parser.zig").Instruction, x: Value, dimensions: ?usize) anyerror!Value {
    const function = switch (instruction) {
        .unc => |f| f,
        .unj => |f| f,
        .uny => |f| f,
        else => unreachable,
    };
    const from_end = instruction == .uny;
    const name: []const u8 = switch (instruction) {
        .unc => "Unc",
        .unj => "Unj",
        else => "Uny",
    };
    if (functionArity(function.*) != 2) {
        reportUnc(name, x, "{s} needs a dyadic function, but it was given one of arity {?d}.", .{ name, functionArity(function.*) });
        return error.WrongNumberOfArguments;
    }
    const pair = if (x.tuple) |tuple| blk: {
        if (dimensions != null and dimensions.? != 0) {
            reportUnc(name, x, "{s} on a tuple only splits its top level (rank 0), but rank {d} was selected.", .{ name, dimensions.? });
            return error.InvalidAxis;
        }
        if (tuple.len < 2) {
            reportUnc(name, x, "{s} splits x into two arguments, so a tuple x needs 2 or more items, but it has {d}.", .{ name, tuple.len });
            return error.WrongNumberOfArguments;
        }
        if (from_end) break :blk [2]Value{ if (tuple.len == 2) tuple[0] else .{ .tuple = tuple[0 .. tuple.len - 1] }, tuple[tuple.len - 1] };
        break :blk [2]Value{ tuple[0], if (tuple.len == 2) tuple[1] else .{ .tuple = tuple[1..] } };
    } else blk: {
        if (x.shape.len == 0) {
            reportUnc(name, x, "{s} splits x into two arguments, but x is a scalar.", .{name});
            return error.WrongNumberOfArguments;
        }
        const rank = dimensions orelse x.shape.len - 1;
        if (rank >= x.shape.len) {
            reportUnc(name, x, "{s} splits an axis of rank-{d} components, so x needs rank {d} or more, but x has rank {d}.", .{ name, rank, rank + 1, x.shape.len });
            return error.InvalidAxis;
        }
        const axis = x.shape.len - rank - 1;
        const count = x.shape[axis];
        if (count < 2) {
            reportUnc(name, x, "{s} splits axis {d} of x into two arguments, so that axis needs length 2 or more, but it has length {d}.", .{ name, axis, count });
            return error.WrongNumberOfArguments;
        }
        const axis_polymorphic = @import("builtins/axis_polymorphic.zig");
        const parts = try if (from_end) axis_polymorphic.unsnocComponents(memory.allocator(), x, rank) else if (instruction == .unj) axis_polymorphic.unjoinComponents(memory.allocator(), x, rank) else axis_polymorphic.unconsComponents(memory.allocator(), x, rank);
        break :blk [2]Value{ parts.tuple.?[0], parts.tuple.?[1] };
    };
    return evaluateScope(memory, &.{function.*}, pair[0], pair[1]);
}

/// Explain why Unc, Unj or Uny could not split its argument.
fn reportUnc(name: []const u8, x: Value, comptime reason: []const u8, args: anytype) void {
    std.debug.print("Error in {s}\n", .{name});
    if (x.tuple) |tuple| std.debug.print("  x: tuple of {d} items\n", .{tuple.len}) else std.debug.print("  x: shape {any}\n", .{x.shape});
    if (x.tuple != null or x.data.len <= 64) {
        var buffer: [4096]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buffer);
        if (writeValue(&writer, x)) |_| std.debug.print("  x = {s}\n", .{writer.buffered()}) else |_| {}
    }
    std.debug.print("  " ++ reason ++ "\n", args);
}

/// Explain an axis selection the argument's rank cannot satisfy.
fn reportInvalidAxis(c: @FieldType(@import("parser.zig").Instruction, "component"), x: Value, y: Value) void {
    const name = switch (c.function.*) {
        .primitive => |primitive| primitive,
        .partial => |partial| partial.name,
        else => @tagName(c.function.*),
    };
    const suffix: []const u8 = if (c.dimensions) |rank| switch (rank) {
        0 => "",
        1 => ".vec",
        2 => ".mat",
        else => "",
    } else if (c.leading_axes == 1) ".blocks" else ".cells";
    std.debug.print("InvalidAxis in {s}{s}\n", .{ name, suffix });
    if (x.tuple != null) std.debug.print("  x: tuple\n", .{}) else std.debug.print("  x: shape {any}\n", .{x.shape});
    if (functionArity(c.function.*) == 2) {
        if (y.tuple != null) std.debug.print("  y: tuple\n", .{}) else std.debug.print("  y: shape {any}\n", .{y.shape});
    }
    if (c.dimensions) |rank| {
        if (x.tuple == null and x.shape.len <= rank)
            std.debug.print("  {s}{s} works on an axis of rank-{d} components, so x needs rank {d} or more, but x has rank {d}.\n", .{ name, suffix, rank, rank + 1, x.shape.len });
    } else if (x.tuple == null) {
        std.debug.print("  {s}{s} needs x to have rank {d} or more, but x has rank {d}.\n", .{ name, suffix, c.leading_axes + c.type_shape.len, x.shape.len });
    }
}

/// Component dimensions are trailing storage dimensions, after the operated axis.
fn componentOperation(memory: *ReservedBumpAllocator, c: @FieldType(@import("parser.zig").Instruction, "component"), x: Value, y: Value) anyerror!Value {
    // Relative components leave a vector of blocks or a matrix of cells.
    // Keep block's null rank for leading-axis tuple/scalar selection.
    const selected_dimensions: ?usize = if (c.dimensions) |rank| rank else if (c.leading_axes == 1) null else blk: {
        if (x.tuple != null or x.shape.len < c.leading_axes + c.type_shape.len) return error.InvalidAxis;
        break :blk x.shape.len - c.leading_axes;
    };
    const selection = c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "select");
    const bound_selection = c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "select");
    if (selection or bound_selection) {
        if (x.tuple == null and (x.shape.len < c.type_shape.len or
            !std.mem.eql(usize, x.shape[x.shape.len - c.type_shape.len ..], c.type_shape))) return error.ShapeMismatch;
        if (x.tuple != null and c.type_shape.len != 0) return error.ExpectedArray;
        return @import("builtins/axis_polymorphic.zig").selectComponents(memory.allocator(), x, if (bound_selection) c.function.partial.argument else y, selected_dimensions);
    }
    if (c.function.* == .unc or c.function.* == .unj or c.function.* == .uny) {
        if (x.tuple != null and c.type_shape.len != 0) return error.ExpectedArray;
        if (x.tuple == null and (x.shape.len < c.type_shape.len or
            !std.mem.eql(usize, x.shape[x.shape.len - c.type_shape.len ..], c.type_shape))) return error.ShapeMismatch;
        return uncOperation(memory, c.function.*, x, selected_dimensions);
    }
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "inv"))
        return @import("builtins/axis_polymorphic.zig").invComponents(memory.allocator(), x, c.dimensions orelse return error.InvalidAxis);
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "couple"))
        return @import("builtins/axis_polymorphic.zig").coupleComponents(memory.allocator(), x, y, c.dimensions orelse return error.InvalidAxis);
    inline for (.{ "join", "adjoin" }) |concatenation| {
        if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, concatenation)) or
            (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, concatenation)))
        {
            const other = if (c.function.* == .partial) c.function.partial.argument else y;
            if (x.tuple != null or other.tuple != null) return error.ExpectedArray;
            // `.block` and `.cell` count back from the rank of the higher-rank argument.
            const rank = c.dimensions orelse std.math.sub(usize, @max(x.shape.len, other.shape.len), c.leading_axes) catch return error.InvalidAxis;
            const polymorphic = @import("builtins/axis_polymorphic.zig");
            return (if (comptime std.mem.eql(u8, concatenation, "join")) polymorphic.joinComponents else polymorphic.adjoinComponents)(memory.allocator(), x, other, rank);
        }
    }
    if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "reshape")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "reshape")))
        return @import("builtins/axis_polymorphic.zig").reshapeComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, c.dimensions orelse return error.InvalidAxis);
    if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "equals")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "equals")))
        return @import("builtins/pervasives.zig").equalsComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, c.dimensions orelse return error.InvalidAxis);
    if (c.function.* == .table) {
        if (c.type_shape.len != 0) return error.InvalidComponent;
        const y_side = c.y orelse @import("parser.zig").TableSide{};
        return hofs.table(memory, x, y, c.function.table, if (c.dimensions) |rank| .{ .rank = rank } else .{ .leading = c.leading_axes }, if (y_side.dimensions) |rank| .{ .rank = rank } else .{ .leading = y_side.leading_axes });
    }
    if (x.tuple != null and ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "indexin")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "indexin"))))
        return @import("builtins/axis_polymorphic.zig").indexinComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, 1);
    if (c.function.* == .where) {
        if (c.type_shape.len != 0) return error.InvalidComponent;
        return hofs.where(memory, x, y, c.function.where, if (c.dimensions) |rank| .{ .rank = rank } else .{ .leading = c.leading_axes });
    }
    if (c.function.* == .switch_list) {
        if (c.type_shape.len != 0) return error.InvalidComponent;
        return hofs.switchComponents(memory, x, y, c.function, selected_dimensions orelse return error.InvalidComponent);
    }
    if (x.tuple != null) return expectedArray("component", x);
    if (x.shape.len < c.type_shape.len or
        !std.mem.eql(usize, x.shape[x.shape.len - c.type_shape.len ..], c.type_shape)) return error.ShapeMismatch;
    if (x.shape.len <= c.type_shape.len) return error.InvalidAxis;
    const dimensions = selected_dimensions orelse if (x.shape.len > 0) x.shape.len - 1 else 0;
    if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "indexin")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "indexin")))
        return @import("builtins/axis_polymorphic.zig").indexinComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, selected_dimensions orelse x.shape.len);
    // A lone component (no axis to reduce along) reduces to itself.
    if (dimensions == x.shape.len and c.function.* == .reduce) return x;
    if (dimensions >= x.shape.len) return error.InvalidAxis;
    if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "memberof")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "memberof")))
        return @import("builtins/axis_polymorphic.zig").memberofComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, dimensions);
    if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "keep")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "keep")))
        return @import("builtins/axis_polymorphic.zig").keepComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, dimensions);
    inline for (.{ "take", "drop" }) |name| {
        if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, name)) or
            (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, name)))
            return @field(@import("builtins/axis_polymorphic.zig"), name ++ "Components")(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, dimensions);
    }
    if ((c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "rotate")) or
        (c.function.* == .partial and std.mem.eql(u8, c.function.partial.name, "rotate")))
        return @import("builtins/rotate.zig").rotateComponents(memory.allocator(), x, if (c.function.* == .partial) c.function.partial.argument else y, dimensions);
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "sort"))
        return @import("builtins/axis_polymorphic.zig").sortComponents(memory.allocator(), x, dimensions);
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "reverse"))
        return @import("builtins/axis_polymorphic.zig").reverseComponents(memory.allocator(), x, dimensions);
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "deduplicate"))
        return @import("builtins/axis_polymorphic.zig").deduplicateComponents(memory.allocator(), x, dimensions);
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "all_equal"))
        return @import("builtins/axis_polymorphic.zig").allEqualComponents(memory.allocator(), x, dimensions);
    if (c.function.* == .primitive and std.mem.eql(u8, c.function.primitive, "unkeep"))
        return @import("builtins/axis_polymorphic.zig").unkeepComponents(memory.allocator(), x, dimensions);
    if (c.function.* == .each) return hofs.each(memory, x, c.function.each, null, dimensions);
    if (c.function.* == .find) return hofs.find(memory, x, c.function.find, dimensions);
    if (c.function.* == .tuples) return hofs.tuples(memory, x, y, c.function.tuples, dimensions);
    if (c.function.* == .map_scan or c.function.* == .map_fold) return hofs.mapScan(memory, x, c.function.*, dimensions);
    const a = memory.allocator();
    const axis = x.shape.len - dimensions - 1;
    const width = x.shape[axis];
    const cell_shape = x.shape[axis + 1 ..];
    var cell_size: usize = 1;
    for (cell_shape) |dim| cell_size *= dim;
    var count: usize = 1;
    for (x.shape[0..axis]) |dim| count *= dim;
    const is_reduce = c.function.* == .reduce;
    const is_fold = c.function.* == .fold;
    const is_scan = c.function.* == .scan;
    const seeded = is_fold or is_scan;
    const final_only = is_reduce or is_fold;
    const is_partials = c.function.* == .partials;
    if (is_reduce or is_fold or is_scan or is_partials) {
        const function = if (is_reduce) c.function.reduce else if (is_fold) c.function.fold.function else if (is_scan) c.function.scan.function else c.function.partials;
        if (functionArity(function.*) != 2) return error.WrongNumberOfArguments;
        if (!seeded and width == 0) return hofs.emptyMonoidFold(memory, x, function, axis, final_only);
        if (seeded) return hofs.seededFold(memory, x, y, function, axis, final_only, is_scan and c.function.scan.exclusive, true, is_fold and c.function.fold.transform);
        if (hofs.booleanOp(function)) |is_or| return hofs.booleanFold(a, x, if (seeded) y else null, axis, final_only, is_scan and c.function.scan.exclusive, seeded, is_or);
        if (final_only and count > 0) {
            var data: std.ArrayList(f64) = .empty;
            var result_shape: ?[]const usize = null;
            for (0..count) |i| {
                const start = i * width * cell_size;
                const checkpoint = memory.checkpoint();
                var accumulator: Value = if (seeded) y else .{ .data = x.data[start..][0..cell_size], .shape = cell_shape };
                for (if (seeded) @as(usize, 0) else 1..width) |j| {
                    if (hofs.booleanAbsorbed(hofs.booleanD(function), accumulator)) break;
                    const next: Value = .{ .data = x.data[start + j * cell_size ..][0..cell_size], .shape = cell_shape };
                    const result = try evaluateScope(memory, &.{function.*}, accumulator, next);
                    if (result.tuple != null) return error.ShapeMismatch;
                    if (!std.mem.eql(usize, result.shape, accumulator.shape))
                        return shapeMismatch("accumulator changed shape in reduce", &.{ accumulator, result });
                    accumulator = try @import("memory.zig").ReturnImpl(memory, checkpoint, result);
                }
                if (accumulator.tuple != null) return error.ShapeMismatch;
                if (result_shape) |expected| {
                    if (!std.mem.eql(usize, expected, accumulator.shape)) return error.ShapeMismatch;
                } else {
                    result_shape = try a.dupe(usize, accumulator.shape);
                }
                try data.appendSlice(a, accumulator.data);
            }
            return .{
                .data = try data.toOwnedSlice(a),
                .shape = try std.mem.concat(a, usize, &.{ x.shape[0..axis], result_shape.? }),
            };
        }
        const exclusive = is_scan and c.function.scan.exclusive;
        const output_width = if (final_only) 1 else width + @as(usize, if (seeded and !exclusive) 1 else 0);
        const shape = try a.alloc(usize, x.shape.len - @as(usize, if (final_only) 1 else 0));
        @memcpy(shape[0..axis], x.shape[0..axis]);
        if (final_only) {
            @memcpy(shape[axis..], cell_shape);
        } else {
            shape[axis] = output_width;
            @memcpy(shape[axis + 1 ..], cell_shape);
        }
        const data = try a.alloc(f64, count * output_width * cell_size);
        // Keep one cell accumulator and reclaim each operand's temporaries.
        const accumulator = try a.alloc(f64, cell_size);
        for (0..count) |i| {
            const start = i * width * cell_size;
            @memcpy(accumulator, if (seeded) y.data else x.data[start..][0..cell_size]);
            const output_start = i * output_width * cell_size;
            if (!final_only and output_width > 0) @memcpy(data[output_start..][0..cell_size], accumulator);
            for (if (seeded) @as(usize, 0) else 1..width - @as(usize, if (exclusive and width > 0) 1 else 0)) |j| {
                if (hofs.booleanAbsorbed(hofs.booleanD(function), .{ .data = accumulator, .shape = cell_shape })) {
                    if (!final_only) {
                        for (j..width - @as(usize, if (exclusive and width > 0) 1 else 0)) |remaining| {
                            const offset = output_start + (remaining + @as(usize, if (seeded) 1 else 0)) * cell_size;
                            @memcpy(data[offset..][0..cell_size], accumulator);
                        }
                    }
                    break;
                }
                const checkpoint = memory.checkpoint();
                const acc: Value = .{ .data = accumulator, .shape = cell_shape };
                const next: Value = .{ .data = x.data[start + j * cell_size ..][0..cell_size], .shape = cell_shape };
                const result = try evaluateScope(memory, &.{function.*}, acc, next);
                if (result.tuple != null or !std.mem.eql(usize, result.shape, cell_shape) or result.data.len != cell_size) return error.ShapeMismatch;
                @memcpy(accumulator, result.data);
                memory.restore(checkpoint);
                if (!final_only) {
                    const offset = output_start + (j + @as(usize, if (seeded) 1 else 0)) * cell_size;
                    @memcpy(data[offset..][0..cell_size], accumulator);
                }
            }
            if (final_only) @memcpy(data[output_start..][0..cell_size], accumulator);
        }
        return .{ .data = data, .shape = shape };
    }
    return @import("builtins/axis_polymorphic.zig").unconsComponents(a, x, dimensions);
}
