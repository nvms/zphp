const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const std = @import("std");
const posix = std.posix;
const Value = @import("../runtime/value.zig").Value;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const NativeContext = @import("../runtime/vm.zig").NativeContext;
const VM = @import("../runtime/vm.zig").VM;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const entries = .{
    .{ "pcntl_fork", native_pcntl_fork },
    .{ "pcntl_wait", native_pcntl_wait },
    .{ "pcntl_waitpid", native_pcntl_waitpid },
    .{ "pcntl_exec", native_pcntl_exec },
    .{ "pcntl_alarm", native_pcntl_alarm },
    .{ "pcntl_signal", native_pcntl_signal },
    .{ "pcntl_signal_get_handler", native_pcntl_signal_get_handler },
    .{ "pcntl_signal_dispatch", native_pcntl_signal_dispatch },
    .{ "pcntl_async_signals", native_pcntl_async_signals },
    .{ "pcntl_wifexited", native_pcntl_wifexited },
    .{ "pcntl_wexitstatus", native_pcntl_wexitstatus },
    .{ "pcntl_wifsignaled", native_pcntl_wifsignaled },
    .{ "pcntl_wtermsig", native_pcntl_wtermsig },
    .{ "pcntl_wifstopped", native_pcntl_wifstopped },
    .{ "pcntl_wstopsig", native_pcntl_wstopsig },
    .{ "pcntl_get_last_error", native_pcntl_get_last_error },
    .{ "pcntl_errno", native_pcntl_get_last_error },
    .{ "pcntl_strerror", native_pcntl_strerror },
    .{ "pcntl_sigprocmask", native_pcntl_sigprocmask },
};

extern "c" fn strerror(errnum: c_int) ?[*:0]const u8;
extern "c" fn alarm(seconds: c_uint) c_uint;
extern "c" fn execve(path: [*:0]const u8, argv: [*]const ?[*:0]const u8, envp: [*]const ?[*:0]const u8) c_int;

// NSIG on linux (SIGRTMAX + 1), php's num_signals
const MAX_SIG: usize = 65;

var pending_signals: [MAX_SIG]std.atomic.Value(u32) = blk: {
    var arr: [MAX_SIG]std.atomic.Value(u32) = undefined;
    for (&arr) |*a| a.* = std.atomic.Value(u32).init(0);
    break :blk arr;
};

var signal_handlers: [MAX_SIG]Value = blk: {
    var arr: [MAX_SIG]Value = undefined;
    for (&arr) |*a| a.* = .null;
    break :blk arr;
};

var async_enabled: bool = false;
var last_errno: c_int = 0;

// a signal arrived while pcntl_async_signals() is on: php's EG(vm_interrupt),
// which the vm takes as an internal call returns (VM.invokeNative)
pub var async_pending = std.atomic.Value(bool).init(false);

fn cHandler(sig: posix.SIG) callconv(.c) void {
    const idx: usize = @intFromEnum(sig);
    if (idx < MAX_SIG) _ = pending_signals[idx].fetchAdd(1, .seq_cst);
    if (async_enabled) async_pending.store(true, .seq_cst);
}

fn native_pcntl_fork(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    // flush any buffered output BEFORE fork so the parent's stdout isn't
    // re-emitted by every child when they exit
    ctx.vm.flushOutputToStdout();
    const pid = std.c.fork();
    if (pid < 0) {
        last_errno = std.c._errno().*;
        return NativeResult.scalar(.{ .int = -1 });
    }
    return NativeResult.scalar(.{ .int = @intCast(pid) });
}

fn native_pcntl_wait(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var status: c_int = 0;
    const options: c_int = if (args.len > 1 and args[1] == .int) @intCast(args[1].int) else 0;
    const rc = std.c.waitpid(-1, &status, options);
    if (args.len > 0) {
        ctx.setCallerVar(0, args.len, .{ .int = @intCast(status) });
    }
    if (rc < 0) last_errno = std.c._errno().*;
    return NativeResult.scalar(.{ .int = @intCast(rc) });
}

fn native_pcntl_waitpid(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.{ .int = -1 });
    var status: c_int = 0;
    // pid and options narrow as C's parameters do, as in php
    const options: c_int = if (args.len > 2 and args[2] == .int) @truncate(args[2].int) else 0;
    const rc = std.c.waitpid(@truncate(args[0].int), &status, options);
    if (args.len > 1) {
        ctx.setCallerVar(1, args.len, .{ .int = @intCast(status) });
    }
    if (rc < 0) last_errno = std.c._errno().*;
    return NativeResult.scalar(.{ .int = @intCast(rc) });
}

fn native_pcntl_exec(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const path_z = try ctx.allocator.dupeSentinel(u8, args[0].string.bytes(), 0);
    defer ctx.allocator.free(path_z);

    var argv = std.ArrayListUnmanaged(?[*:0]const u8).empty;
    defer {
        for (argv.items) |a| if (a) |s| ctx.allocator.free(std.mem.span(s));
        argv.deinit(ctx.allocator);
    }
    try argv.append(ctx.allocator, (try ctx.allocator.dupeSentinel(u8, args[0].string.bytes(), 0)).ptr);
    if (args.len > 1 and args[1] == .array) {
        for (args[1].array.entries.items) |entry| {
            const s = switch (entry.value) {
                .string => |str| str.bytes(),
                else => continue,
            };
            try argv.append(ctx.allocator, (try ctx.allocator.dupeSentinel(u8, s, 0)).ptr);
        }
    }
    try argv.append(ctx.allocator, null);

    var envp = std.ArrayListUnmanaged(?[*:0]const u8).empty;
    defer {
        for (envp.items) |e| if (e) |s| ctx.allocator.free(std.mem.span(s));
        envp.deinit(ctx.allocator);
    }
    if (args.len > 2 and args[2] == .array) {
        for (args[2].array.entries.items) |entry| {
            const k = switch (entry.key) {
                .string => |s| s.bytes(),
                .int => |i| try std.fmt.allocPrint(ctx.allocator, "{d}", .{i}),
            };
            defer if (entry.key == .int) ctx.allocator.free(k);
            const v = switch (entry.value) {
                .string => |s| s.bytes(),
                else => continue,
            };
            const tmp = try std.fmt.allocPrint(ctx.allocator, "{s}={s}", .{ k, v });
            defer ctx.allocator.free(tmp);
            const ev = try ctx.allocator.dupeSentinel(u8, tmp, 0);
            try envp.append(ctx.allocator, ev.ptr);
        }
        try envp.append(ctx.allocator, null);
    } else {
        try envp.append(ctx.allocator, null);
    }

    const rc = execve(path_z, argv.items.ptr, envp.items.ptr);
    last_errno = std.c._errno().*;
    return NativeResult.scalar(.{ .bool = rc == 0 });
}

fn native_pcntl_alarm(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.{ .int = 0 });
    const prev = alarm(@truncate(@as(u64, @bitCast(args[0].int))));
    return NativeResult.scalar(.{ .int = @intCast(prev) });
}

pub fn releaseHandlers(vm: *VM) void {
    for (&signal_handlers) |*slot| {
        vm.releaseValue(slot.*);
        slot.* = .null;
    }
}

fn signalValueError(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("ValueError", msg);
    return error.RuntimeError;
}

fn native_pcntl_signal(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .int) return NativeResult.scalar(.{ .bool = false });
    if (args[0].int < 1) return signalValueError(ctx, "pcntl_signal(): Argument #1 ($signal) must be greater than or equal to 1", .{});
    if (args[0].int >= MAX_SIG) return signalValueError(ctx, "pcntl_signal(): Argument #1 ($signal) must be less than {d}", .{MAX_SIG});
    const sig: usize = @intCast(args[0].int);

    // SIG_DFL (0), SIG_IGN (1) are the only special int values PHP uses
    if (args[1] == .int and (args[1].int == 0 or args[1].int == 1)) {
        const action: usize = if (args[1].int == 0)
            @intFromPtr(@as(*const anyopaque, @ptrCast(&std.c.SIG.DFL)))
        else
            @intFromPtr(@as(*const anyopaque, @ptrCast(&std.c.SIG.IGN)));
        _ = action;
        var sa = posix.Sigaction{
            .handler = .{ .handler = if (args[1].int == 0) posix.SIG.DFL else posix.SIG.IGN },
            .mask = posix.sigemptyset(),
            .flags = 0,
        };
        posix.sigaction(@enumFromInt(sig), &sa, null);
        ctx.vm.releaseValue(signal_handlers[sig]);
        signal_handlers[sig] = .null;
        return NativeResult.scalar(.{ .bool = true });
    }

    // the handler table owns its callables
    VM.retainValue(args[1]);
    ctx.vm.releaseValue(signal_handlers[sig]);
    signal_handlers[sig] = args[1];

    var sa = posix.Sigaction{
        .handler = .{ .handler = cHandler },
        .mask = posix.sigemptyset(),
        .flags = 0,
    };
    posix.sigaction(@enumFromInt(sig), &sa, null);
    return NativeResult.scalar(.{ .bool = true });
}

fn native_pcntl_signal_get_handler(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.{ .int = 0 });
    if (args[0].int < 1 or args[0].int >= MAX_SIG) return signalValueError(ctx, "pcntl_signal_get_handler(): Argument #1 ($signal) must be between 1 and {d}", .{MAX_SIG - 1});
    const sig: usize = @intCast(args[0].int);
    if (signal_handlers[sig] == .null) return NativeResult.scalar(.{ .int = 0 }); // SIG_DFL
    return NativeResult.share(signal_handlers[sig]);
}

fn native_pcntl_signal_dispatch(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    try dispatch(ctx);
    return NativeResult.scalar(.{ .bool = true });
}

// pcntl_signal_dispatch(): the handlers of the signals that arrived, called
// from the running internal function
pub fn dispatch(ctx: *NativeContext) RuntimeError!void {
    // no fiber switch inside a signal handler (zend_fiber_switch_block)
    ctx.vm.fiber_switch_blocked += 1;
    defer ctx.vm.fiber_switch_blocked -= 1;
    var i: usize = 1;
    while (i < MAX_SIG) : (i += 1) {
        const pending = pending_signals[i].swap(0, .seq_cst);
        if (pending == 0) continue;
        const cb = signal_handlers[i];
        if (cb == .null) continue;
        if (cb == .string) cb.string.retain();
        defer if (cb == .string) cb.string.release();
        const sig_val = Value{ .int = @intCast(i) };
        const sigi_val = Value{ .int = @intCast(i) };
        const info_arr = try ctx.createArray();
        try info_arr.set(ctx.allocator, .{ .string = Value.String.borrowed("signo") }, sigi_val);
        const argv = [_]Value{ sig_val, .{ .array = info_arr } };
        // call_user_function: what a handler throws goes on out of the
        // dispatch, and no later handler is called while it is pending
        _ = ctx.invokeCallable(cb, &argv) catch |err| {
            if (ctx.vm.pending_exception != null or ctx.vm.exit_requested) return err;
            continue;
        };
    }
}

fn native_pcntl_async_signals(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const prev = async_enabled;
    if (args.len > 0 and args[0] == .bool) async_enabled = args[0].bool;
    // signals that arrived before are taken at the next interrupt point
    if (async_enabled) for (&pending_signals) |*p| {
        if (p.load(.seq_cst) != 0) async_pending.store(true, .seq_cst);
    };
    return NativeResult.scalar(.{ .bool = prev });
}

inline fn wifexited(st: c_int) bool {
    return (st & 0x7f) == 0;
}
inline fn wexitstatus(st: c_int) c_int {
    return (st >> 8) & 0xff;
}
inline fn wifsignaled(st: c_int) bool {
    const s = st & 0x7f;
    return s != 0 and s != 0x7f;
}
inline fn wtermsig(st: c_int) c_int {
    return st & 0x7f;
}
inline fn wifstopped(st: c_int) bool {
    return (st & 0xff) == 0x7f;
}
inline fn wstopsig(st: c_int) c_int {
    return (st >> 8) & 0xff;
}

fn intArg(args: []const Value) c_int {
    if (args.len < 1 or args[0] != .int) return 0;
    return @intCast(args[0].int);
}

fn native_pcntl_wifexited(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = wifexited(intArg(args)) });
}
fn native_pcntl_wexitstatus(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = @intCast(wexitstatus(intArg(args))) });
}
fn native_pcntl_wifsignaled(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = wifsignaled(intArg(args)) });
}
fn native_pcntl_wtermsig(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = @intCast(wtermsig(intArg(args))) });
}
fn native_pcntl_wifstopped(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = wifstopped(intArg(args)) });
}
fn native_pcntl_wstopsig(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = @intCast(wstopsig(intArg(args))) });
}

fn native_pcntl_get_last_error(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = @intCast(last_errno) });
}

fn native_pcntl_strerror(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.literal("");
    const s = strerror(@intCast(args[0].int)) orelse return NativeResult.literal("");
    var i: usize = 0;
    while (s[i] != 0) : (i += 1) {}
    return NativeResult.copyString(ctx.allocator, s[0..i]);
}

fn maskFailure() Value {
    last_errno = std.c._errno().*;
    return .{ .bool = false };
}

fn native_pcntl_sigprocmask(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .int or args[1] != .array) {
        last_errno = @intFromEnum(posix.E.INVAL);
        return NativeResult.scalar(.{ .bool = false });
    }
    const how = std.math.cast(c_int, args[0].int) orelse {
        last_errno = @intFromEnum(posix.E.INVAL);
        return NativeResult.scalar(.{ .bool = false });
    };
    // Use libc's sigset_t and helpers: Darwin's set is a scalar, Linux's
    // is an array, and the libc ABI need not match the kernel syscall ABI.
    var set: std.c.sigset_t = undefined;
    if (std.c.sigemptyset(&set) != 0) return NativeResult.scalar(maskFailure());
    for (args[1].array.entries.items) |entry| {
        const sig = std.math.cast(c_int, entry.value.toInt()) orelse {
            last_errno = @intFromEnum(posix.E.INVAL);
            return NativeResult.scalar(.{ .bool = false });
        };
        // Darwin's libc helpers do not reject every out-of-range signal.
        if (sig <= 0 or sig >= std.c.NSIG) {
            last_errno = @intFromEnum(posix.E.INVAL);
            return NativeResult.scalar(.{ .bool = false });
        }
        if (std.c.sigaddset(&set, @enumFromInt(sig)) != 0) return NativeResult.scalar(maskFailure());
    }
    var old: std.c.sigset_t = undefined;
    if (std.c.sigprocmask(how, &set, &old) != 0) return NativeResult.scalar(maskFailure());
    if (args.len > 2) {
        const result = try ctx.createArray();
        var sig: c_int = 1;
        while (sig < std.c.NSIG) : (sig += 1) {
            if (std.c.sigismember(&old, @enumFromInt(sig)) == 1)
                try result.append(ctx.allocator, .{ .int = sig });
        }
        ctx.setCallerVar(2, args.len, .{ .array = result });
    }
    return NativeResult.scalar(.{ .bool = true });
}

pub fn isAsyncEnabled() bool {
    return async_enabled;
}

pub fn hasPendingSignals() bool {
    var i: usize = 1;
    while (i < MAX_SIG) : (i += 1) {
        if (pending_signals[i].load(.acquire) != 0) return true;
    }
    return false;
}

pub fn dispatchPending(ctx: *NativeContext) void {
    _ = native_pcntl_signal_dispatch(ctx, &[_]Value{}) catch {};
}

test {}
