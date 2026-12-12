const std = @import("std");
const runtime = @import("anathame").runtime;
const Mode = @import("anathame").display.Mode;
pub fn main(init: std.process.Init) !void {
    @import("anathame").console.init();

    var memory = try @import("anathame").ReservedBumpAllocator.init(4 * 1024 * 1024 * 1024);
    defer memory.deinit();
    const a = memory.allocator();
    const raw_args = try init.minimal.args.toSlice(a);
    var positional: std.ArrayList([]const u8) = .empty;
    try positional.append(a, raw_args[0]);
    var index: usize = 1;
    var options = true;
    while (index < raw_args.len) : (index += 1) {
        const argument = raw_args[index];
        if (options and std.mem.eql(u8, argument, "--")) {
            options = false;
        } else if (options and std.mem.eql(u8, argument, "--env")) {
            index += 1;
            if (index == raw_args.len) return error.ExpectedEnvironmentAssignment;
            const assignment = raw_args[index];
            const equals = std.mem.indexOfScalar(u8, assignment, '=') orelse return error.ExpectedEnvironmentAssignment;
            try @import("anathame").environment.set(a, assignment[0..equals], assignment[equals + 1 ..]);
        } else {
            try positional.append(a, argument);
        }
    }
    const args = positional.items;
    if (args.len >= 2 and std.mem.eql(u8, args[1], "watch")) return watch(&memory, init.io, raw_args, args[2..]);
    if (args.len >= 2 and std.mem.eql(u8, args[1], "run")) return run(&memory, init.io, args[2..]);
    if (args.len >= 3 and std.mem.eql(u8, args[1], "fmt")) {
        for (args[2..]) |path| _ = formatFile(a, init.io, path) catch |err| {
            std.debug.print("{s}: {s}\n", .{ path, @errorName(err) });
            std.process.exit(1);
        };
        return;
    }
    const is_test = args.len >= 2 and std.mem.eql(u8, args[1], "test");
    const is_eval = args.len >= 2 and std.mem.eql(u8, args[1], "eval");
    if ((!is_eval and !is_test) or args.len < (if (is_test) @as(usize, 4) else 3)) {
        std.debug.print("Usage: anathame [--env NAME=value] eval <code> [first-value] [second-value]\n       anathame [--env NAME=value] test <code> [first-value] [second-value] <expected>\n       anathame [--env NAME=value] run <file> [-x value | -x @path] [-y value | -y @path]\n       anathame [--env NAME=value] watch <file> [-x value | -x @path] [-y value | -y @path]\n       anathame fmt <file>...\n", .{});
        return error.InvalidArguments;
    }
    const input_end = if (is_test) args.len - 1 else args.len;
    const input = if (input_end == 3) null else try std.mem.join(a, "; ", args[3..input_end]);
    const values = runtime.evaluate(&memory, args[2], input) catch |err| {
        std.debug.print("{s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    if (is_test) {
        runtime.expectOutput(a, values, args[args.len - 1]) catch |err| {
            std.debug.print("{s}\n", .{@errorName(err)});
            if (err == error.OutputMismatch) {
                try writeOutput(&memory, init.io, values, "Actual output:\n", displayMode(args[2]));
            }
            std.process.exit(1);
        };
        return;
    }
    try writeOutput(&memory, init.io, values, "", displayMode(args[2]));
}

/// How to print the results: a `# Display.string` comment line prints them as
/// strings, as `debug.str` does, and `# Display.complex` as complex numbers,
/// as `debug.complex` does, and `# Display.vec` as strands, as `debug.vec` does.
fn displayMode(code: []const u8) Mode {
    var lines = std.mem.splitScalar(u8, code, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, trimmed, "#")) continue;
        const comment = std.mem.trim(u8, trimmed[1..], " \t");
        if (std.mem.eql(u8, comment, "Display.string") or std.mem.eql(u8, comment, "Display.string!")) return .strings;
        if (std.mem.eql(u8, comment, "Display.complex") or std.mem.eql(u8, comment, "Display.complex!")) return .complex;
        if (std.mem.eql(u8, comment, "Display.vec") or std.mem.eql(u8, comment, "Display.vec!")) return .vec;
    }
    return .numbers;
}

fn writeOutput(memory: *@import("anathame").ReservedBumpAllocator, io: std.Io, values: []const runtime.Value, prefix: []const u8, mode: Mode) !void {
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.Writer.initStreaming(.stdout(), io, &buffer);
    try output.interface.writeAll(prefix);
    for (values, 0..) |v, i| {
        if (i > 0) try output.interface.writeAll("\n");
        const checkpoint = memory.checkpoint();
        defer memory.restore(checkpoint);
        var text: std.Io.Writer.Allocating = .init(memory.allocator());
        defer text.deinit();
        if (mode == .numbers)
            try runtime.writeValueAlloc(memory.allocator(), &text.writer, v)
        else
            try @import("anathame").display.writeMode(memory.allocator(), &text.writer, v, mode);
        try @import("anathame").console.write(&output.interface, text.written());
    }
    try output.interface.writeAll("\n");
    try output.interface.flush();
}

const Input = union(enum) { literal: []const u8, path: []const u8 };

const WatchOptions = struct {
    file: []const u8,
    x: ?Input = null,
    y: ?Input = null,
    once: bool = false,

    fn parse(args: []const []const u8) !WatchOptions {
        var file: ?[]const u8 = null;
        var options: WatchOptions = .{ .file = undefined };
        var index: usize = 0;
        while (index < args.len) : (index += 1) {
            const argument = args[index];
            if (std.mem.eql(u8, argument, "--once")) {
                options.once = true;
                continue;
            }
            const is_x = std.mem.eql(u8, argument, "-x");
            if (is_x or std.mem.eql(u8, argument, "-y")) {
                index += 1;
                if (index == args.len) return error.ExpectedFlagValue;
                // `@path` names a file; anything else is a value.
                const value = args[index];
                const input: Input = if (std.mem.startsWith(u8, value, "@")) .{ .path = value[1..] } else .{ .literal = value };
                if (is_x) options.x = input else options.y = input;
            } else if (file == null) {
                file = argument;
            } else return error.InvalidArguments;
        }
        options.file = file orelse return error.InvalidArguments;
        if (options.y != null and options.x == null) return error.SecondValueWithoutFirst;
        // `-x @test.y=1.txt` implies `-y 1` unless -y was given.
        if (options.y == null) if (options.x) |x| if (x == .path) if (embeddedArgument(x.path, "y")) |value| {
            options.y = .{ .literal = value };
        };
        return options;
    }

    /// Finds a `.name=value.` segment in the basename of `path`.
    fn embeddedArgument(path: []const u8, name: []const u8) ?[]const u8 {
        var segments = std.mem.splitScalar(u8, std.fs.path.basename(path), '.');
        while (segments.next()) |segment| {
            if (segment.len > name.len and std.mem.startsWith(u8, segment, name) and segment[name.len] == '=')
                return segment[name.len + 1 ..];
        }
        return null;
    }

    /// Paths whose modification should trigger a rerun.
    fn paths(options: WatchOptions, buffer: *[3][]const u8) []const []const u8 {
        var len: usize = 0;
        buffer[len] = options.file;
        len += 1;
        for ([_]?Input{ options.x, options.y }) |input| if (input) |i| if (i == .path) {
            buffer[len] = i.path;
            len += 1;
        };
        return buffer[0..len];
    }
};

/// Reruns the program whenever the watched files change. Each run happens in a
/// child process because evaluation has no error recovery: a crash or panic
/// only ends that run.
fn watch(memory: *@import("anathame").ReservedBumpAllocator, io: std.Io, raw_args: []const []const u8, args: []const []const u8) !void {
    const options = WatchOptions.parse(args) catch |err| {
        std.debug.print("{s}\nUsage: anathame [--env NAME=value] watch <file> [-x value | -x @path] [-y value | -y @path]\n", .{@errorName(err)});
        std.process.exit(1);
    };
    if (options.once) return runOnce(memory, io, options);

    const a = memory.allocator();
    const argv = try a.alloc([]const u8, raw_args.len + 1);
    argv[0] = try std.process.executablePathAlloc(io, a);
    @memcpy(argv[1..raw_args.len], raw_args[1..]);
    argv[raw_args.len] = "--once";

    var buffer: [3][]const u8 = undefined;
    const paths = options.paths(&buffer);
    var stamps: [3]?i96 = .{ null, null, null };
    while (true) {
        var changed = false;
        for (paths, 0..) |path, i| {
            // A missing file is usually an editor mid-save; wait for it to return.
            const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch continue;
            if (stamps[i] != stat.mtime.nanoseconds) changed = true;
            stamps[i] = stat.mtime.nanoseconds;
        }
        if (changed) {
            // Formatting rewrites the file; record the new mtime so it does not trigger a rerun.
            const checkpoint = memory.checkpoint();
            const formatted = formatFile(memory.allocator(), io, options.file) catch false;
            memory.restore(checkpoint);
            if (formatted) if (std.Io.Dir.cwd().statFile(io, options.file, .{})) |stat| {
                stamps[0] = stat.mtime.nanoseconds;
            } else |_| {};
            std.debug.print("\n\u{2500}\u{2500} {s} \u{2500}\u{2500}\n", .{options.file});
            var child = try std.process.spawn(io, .{ .argv = argv });
            const term = try child.wait(io);
            if (!term.success()) std.debug.print("({f})\n", .{term});
        }
        try io.sleep(.fromMilliseconds(100), .awake);
    }
}

/// Formats the file, then runs the program once, with the same arguments as watch.
fn run(memory: *@import("anathame").ReservedBumpAllocator, io: std.Io, args: []const []const u8) !void {
    const options = WatchOptions.parse(args) catch |err| {
        std.debug.print("{s}\nUsage: anathame [--env NAME=value] run <file> [-x value | -x @path] [-y value | -y @path]\n", .{@errorName(err)});
        std.process.exit(1);
    };
    // As in watch, a file that fails to format is still run, so evaluation reports the error.
    const checkpoint = memory.checkpoint();
    _ = formatFile(memory.allocator(), io, options.file) catch false;
    memory.restore(checkpoint);
    return runOnce(memory, io, options);
}

fn runOnce(memory: *@import("anathame").ReservedBumpAllocator, io: std.Io, options: WatchOptions) !void {
    const a = memory.allocator();
    const cwd = std.Io.Dir.cwd();
    const code = try cwd.readFileAlloc(io, options.file, a, .unlimited);
    var values: std.ArrayList([]const u8) = .empty;
    for ([_]?Input{ options.x, options.y }) |input| if (input) |i| try values.append(a, switch (i) {
        .literal => |literal| literal,
        // File contents become a string literal argument, without the final newline.
        .path => |path| try std.fmt.allocPrint(a, "\"{f}\"", .{std.zig.fmtString(stripFinalNewline(try readInputFile(a, io, path)))}),
    });
    const input = if (values.items.len == 0) null else try std.mem.join(a, "; ", values.items);
    const result = runtime.evaluate(memory, code, input) catch |err| {
        std.debug.print("{s}\n", .{@errorName(err)});
        // Shows where in the interpreter the error was raised (Debug and ReleaseSafe builds only).
        if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
        std.process.exit(1);
    };
    try writeOutput(memory, io, result, "", displayMode(code));
}

/// Reads an `@path` input file, dropping every carriage return: a CRLF file
/// would otherwise leave a `\r` at the end of every line that `lines` splits off.
fn readInputFile(a: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var len: usize = 0;
    for (text) |byte| if (byte != '\r') {
        text[len] = byte;
        len += 1;
    };
    return text[0..len];
}

/// Removes one trailing `\n`.
fn stripFinalNewline(text: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, text, "\n")) text[0 .. text.len - 1] else text;
}

/// Rewrites ASCII combinator names in `path` to Unicode. Returns whether the file changed.
fn formatFile(a: std.mem.Allocator, io: std.Io, path: []const u8) !bool {
    const cwd = std.Io.Dir.cwd();
    const source = try cwd.readFileAlloc(io, path, a, .unlimited);
    const formatted = try @import("anathame").fmt.format(a, source);
    if (std.mem.eql(u8, source, formatted)) return false;
    try cwd.writeFile(io, .{ .sub_path = path, .data = formatted });
    return true;
}
