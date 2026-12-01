// Adapted from oldanathame/vendor/ReservedBumpAllocator; vendored directly.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const windows = std.os.windows;

const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const mem = std.mem;

pub const ReservedBumpAllocator = struct {
    bindings: std.StringHashMapUnmanaged(@import("runtime.zig").Value) = .empty,
    base: [*]u8,
    reserved_len: usize,
    committed_len: usize,
    sentinel: usize,
    page_size: usize,
    wasm_owned: bool = false,

    pub const Error = error{ OutOfMemory, UnsupportedPlatform };
    pub fn init(reserved_len: usize) Error!ReservedBumpAllocator {
        if (reserved_len == 0) return error.OutOfMemory;

        if (comptime builtin.cpu.arch.isWasm()) {
            var memory = try initFixedBuffer(try std.heap.wasm_allocator.alloc(u8, reserved_len));
            memory.wasm_owned = true;
            return memory;
        }
        const page_size = std.heap.pageSize();
        const reserved_len_aligned = mem.alignForward(usize, reserved_len, page_size);
        const raw_ptr = switch (builtin.os.tag) {
            .windows => try virtualAlloc(
                null,
                reserved_len_aligned,
                0x2000,
                0x01,
            ),
            .linux, .macos => blk: {
                const mapped = posix.mmap(
                    null,
                    reserved_len_aligned,
                    @as(posix.PROT, .{}),
                    .{ .TYPE = .PRIVATE, .ANONYMOUS = true },
                    -1,
                    0,
                ) catch return error.OutOfMemory;
                break :blk mapped.ptr;
            },
            else => return error.UnsupportedPlatform,
        };

        return .{
            .base = @ptrCast(raw_ptr),
            .reserved_len = reserved_len_aligned,
            .committed_len = 0,
            .sentinel = 0,
            .page_size = page_size,
        };
    }

    pub fn initFixedBuffer(buffer: []u8) Error!ReservedBumpAllocator {
        if (buffer.len == 0) return error.OutOfMemory;

        return .{
            .base = buffer.ptr,
            .reserved_len = buffer.len,
            .committed_len = buffer.len,
            .sentinel = 0,
            .page_size = 0,
        };
    }

    pub fn deinit(self: *ReservedBumpAllocator) void {
        if (comptime builtin.cpu.arch.isWasm()) {
            if (self.wasm_owned) std.heap.wasm_allocator.free(self.base[0..self.reserved_len]);
        }
        if (self.page_size != 0) {
            switch (builtin.os.tag) {
                .windows => _ = VirtualFree(self.base, 0, 0x8000),
                .linux, .macos => posix.munmap(@alignCast(self.base[0..self.reserved_len])),
                else => unreachable,
            }
        }
        self.* = undefined;
    }

    pub fn allocator(self: *ReservedBumpAllocator) Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    /// Recover the frame allocator when an allocator-generic parser folds code.
    pub fn fromAllocator(a: Allocator) ?*ReservedBumpAllocator {
        if (a.vtable.alloc != alloc) return null;
        return @ptrCast(@alignCast(a.ptr));
    }

    pub fn reset(self: *ReservedBumpAllocator) void {
        self.bindings = .empty;
        self.sentinel = 0;
    }

    pub fn committedBytes(self: *const ReservedBumpAllocator) usize {
        return self.committed_len;
    }

    pub fn reservedBytes(self: *const ReservedBumpAllocator) usize {
        return self.reserved_len;
    }

    pub fn ownsPtr(self: *const ReservedBumpAllocator, ptr: [*]u8) bool {
        return sliceContainsPtr(self.base[0..self.reserved_len], ptr);
    }

    pub fn ownsSlice(self: *const ReservedBumpAllocator, slice: []u8) bool {
        return sliceContainsSlice(self.base[0..self.reserved_len], slice);
    }

    pub fn isLastAllocation(self: *const ReservedBumpAllocator, buf: []u8) bool {
        return @intFromPtr(buf.ptr) + buf.len == @intFromPtr(self.base) + self.sentinel;
    }

    pub fn isNextAllocation(self: *const ReservedBumpAllocator, ptr: [*]u8) bool {
        return @intFromPtr(ptr) == @intFromPtr(self.base) + self.sentinel;
    }

    pub fn reclaim(self: *ReservedBumpAllocator, buf: []u8) []u8 {
        assert(self.ownsSlice(buf));
        assert(self.isNextAllocation(buf.ptr));

        const new_sentinel = self.sentinel + buf.len;
        assert(new_sentinel <= self.reserved_len);

        self.ensureCommitted(new_sentinel) catch @panic("out of memory");
        self.sentinel = new_sentinel;
        return buf;
    }

    fn ensureCommitted(self: *ReservedBumpAllocator, sentinel: usize) Error!void {
        if (self.page_size == 0 or self.committed_len == self.reserved_len) return;

        const needed = mem.alignForward(usize, sentinel, self.page_size);
        if (needed <= self.committed_len) return;
        if (needed > self.reserved_len) return error.OutOfMemory;

        const commit_len = needed - self.committed_len;
        switch (builtin.os.tag) {
            .windows => {
                const commit_ptr: ?*anyopaque = @ptrCast(self.base + self.committed_len);
                _ = try virtualAlloc(
                    commit_ptr,
                    commit_len,
                    0x1000,
                    0x04,
                );
            },
            .linux, .macos => if (std.c.mprotect(@ptrCast(@alignCast(self.base + self.committed_len)), needed - self.committed_len, .{ .READ = true, .WRITE = true }) != 0) return error.OutOfMemory,
            else => return error.UnsupportedPlatform,
        }
        self.committed_len = needed;
    }

    fn alloc(ctx: *anyopaque, n: usize, alignment: mem.Alignment, ra: usize) ?[*]u8 {
        const self: *ReservedBumpAllocator = @ptrCast(@alignCast(ctx));
        _ = ra;

        const ptr_align = alignment.toByteUnits();
        const adjust_off = mem.alignPointerOffset(self.base + self.sentinel, ptr_align) orelse {
            self.reportOutOfMemory(n, "alignment overflow");
            return null;
        };
        const adjusted_index = self.sentinel + adjust_off;
        const new_sentinel = adjusted_index + n;
        if (new_sentinel > self.reserved_len) {
            self.reportOutOfMemory(n, "reservation exhausted");
            return null;
        }

        self.ensureCommitted(new_sentinel) catch {
            self.reportOutOfMemory(n, "OS memory commit failed");
            return null;
        };
        self.sentinel = new_sentinel;
        return self.base + adjusted_index;
    }

    fn reportOutOfMemory(self: *const ReservedBumpAllocator, requested: usize, reason: []const u8) void {
        std.debug.print(
            "\nOutOfMemory ({s}): allocated={d} bytes, committed={d} bytes, reserved={d} bytes, requested={d} bytes\n",
            .{ reason, self.sentinel, self.committed_len, self.reserved_len, requested },
        );
    }

    fn resize(
        ctx: *anyopaque,
        buf: []u8,
        alignment: mem.Alignment,
        new_size: usize,
        return_address: usize,
    ) bool {
        const self: *ReservedBumpAllocator = @ptrCast(@alignCast(ctx));
        _ = alignment;
        _ = return_address;
        assert(@inComptime() or self.ownsSlice(buf));

        if (!self.isLastAllocation(buf)) {
            return new_size <= buf.len;
        }

        if (new_size <= buf.len) {
            self.sentinel -= buf.len - new_size;
            return true;
        }

        const new_sentinel = self.sentinel + (new_size - buf.len);
        if (new_sentinel > self.reserved_len) return false;

        self.ensureCommitted(new_sentinel) catch return false;
        self.sentinel = new_sentinel;
        return true;
    }

    fn remap(
        ctx: *anyopaque,
        memory: []u8,
        alignment: mem.Alignment,
        new_len: usize,
        return_address: usize,
    ) ?[*]u8 {
        return if (resize(ctx, memory, alignment, new_len, return_address)) memory.ptr else null;
    }

    fn free(
        ctx: *anyopaque,
        buf: []u8,
        alignment: mem.Alignment,
        return_address: usize,
    ) void {
        const self: *ReservedBumpAllocator = @ptrCast(@alignCast(ctx));
        _ = alignment;
        _ = return_address;
        assert(@inComptime() or self.ownsSlice(buf));

        if (self.isLastAllocation(buf)) {
            self.sentinel -= buf.len;
        }
    }

    pub fn checkpoint(self: *@This()) usize {
        return self.sentinel;
    }

    pub fn restore(self: *@This(), checkpoint_: usize) void {
        std.debug.assert(checkpoint_ <= self.committed_len);
        std.debug.assert(checkpoint_ <= self.reserved_len);
        self.sentinel = checkpoint_;
    }
};

fn sliceContainsPtr(container: []const u8, ptr: [*]u8) bool {
    return @intFromPtr(ptr) >= @intFromPtr(container.ptr) and
        @intFromPtr(ptr) < (@intFromPtr(container.ptr) + container.len);
}

fn sliceContainsSlice(container: []const u8, slice: []const u8) bool {
    return @intFromPtr(slice.ptr) >= @intFromPtr(container.ptr) and
        (@intFromPtr(slice.ptr) + slice.len) <= (@intFromPtr(container.ptr) + container.len);
}

test "reserved bump allocator commits pages on demand" {
    switch (builtin.os.tag) {
        .windows, .linux, .macos => {},
        else => return error.SkipZigTest,
    }

    var allocator_impl = try ReservedBumpAllocator.init(64 * 1024);
    defer allocator_impl.deinit();

    const allocator = allocator_impl.allocator();
    const page_size = std.heap.pageSize();

    try std.testing.expectEqual(@as(usize, 0), allocator_impl.committedBytes());

    const a = try allocator.alloc(u8, page_size / 2);
    try std.testing.expectEqual(page_size, allocator_impl.committedBytes());

    const b = try allocator.alloc(u8, page_size);
    try std.testing.expect(allocator_impl.committedBytes() >= page_size * 2);

    allocator.free(b);
    allocator.free(a);
}

test "reserved bump allocator reuses last allocation space" {
    switch (builtin.os.tag) {
        .windows, .linux, .macos => {},
        else => return error.SkipZigTest,
    }

    var allocator_impl = try ReservedBumpAllocator.init(64 * 1024);
    defer allocator_impl.deinit();

    const allocator = allocator_impl.allocator();

    const first = try allocator.alloc(u8, 16);
    const second = try allocator.alloc(u8, 16);

    allocator.free(second);
    const third = try allocator.alloc(u8, 16);

    try std.testing.expectEqual(@intFromPtr(second.ptr), @intFromPtr(third.ptr));
    try std.testing.expectEqual(@intFromPtr(first.ptr) + 16, @intFromPtr(third.ptr));
}

test "fixed buffer allocator starts fully committed" {
    var buffer: [256]u8 = undefined;
    var allocator_impl = try ReservedBumpAllocator.initFixedBuffer(&buffer);
    defer allocator_impl.deinit();

    try std.testing.expectEqual(buffer.len, allocator_impl.reservedBytes());
    try std.testing.expectEqual(buffer.len, allocator_impl.committedBytes());
    try std.testing.expect(allocator_impl.ownsPtr(buffer[0..].ptr));
}

test "fixed buffer allocator reuses last allocation space" {
    var buffer: [64]u8 = undefined;
    var allocator_impl = try ReservedBumpAllocator.initFixedBuffer(&buffer);
    defer allocator_impl.deinit();

    const allocator = allocator_impl.allocator();

    const first = try allocator.alloc(u8, 16);
    const second = try allocator.alloc(u8, 16);

    allocator.free(second);
    const third = try allocator.alloc(u8, 16);

    try std.testing.expectEqual(@intFromPtr(second.ptr), @intFromPtr(third.ptr));
    try std.testing.expectEqual(@intFromPtr(first.ptr) + 16, @intFromPtr(third.ptr));
    try std.testing.expectEqual(buffer.len, allocator_impl.committedBytes());
}

extern "kernel32" fn VirtualAlloc(?*anyopaque, usize, u32, u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn VirtualFree(*anyopaque, usize, u32) callconv(.winapi) i32;
fn virtualAlloc(address: ?*anyopaque, size: usize, allocation_type: u32, protection: u32) error{OutOfMemory}!*anyopaque {
    return VirtualAlloc(address, size, allocation_type, protection) orelse error.OutOfMemory;
}
