const std = @import("std");
const Value = @import("../runtime/value.zig").Value;
const NativeContext = @import("../runtime/vm.zig").NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const stream_errors = @import("stream_errors.zig");

const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;

// php ships no pcntl on windows either
const pcntl_entries = if (@import("builtin").os.tag == .windows) .{} else @import("pcntl.zig").entries;
const system_posix_entries = if (@import("builtin").os.tag == .windows) .{} else @import("system.zig").posix_entries;

pub fn register(map: *@import("../runtime/vm.zig").NativeTable, allocator: std.mem.Allocator) !void {
    const modules = .{
        @import("types.zig").entries,
        @import("math.zig").entries,
        @import("strings.zig").entries,
        @import("mbstring/natives.zig").entries,
        @import("string_ports.zig").entries,
        @import("scanf.zig").entries,
        @import("spl_autoload.zig").entries,
        @import("locale.zig").entries,
        @import("formatted_print.zig").entries,
        @import("arrays.zig").entries,
        @import("array_diff.zig").entries,
        @import("array_sort.zig").entries,
        @import("json.zig").entries,
        @import("filesystem.zig").entries,
        @import("stream_filters.zig").entries,
        @import("http.zig").entries,
        @import("output_control.zig").entries,
        @import("zlib_output.zig").entries,
        @import("url_scanner.zig").entries,
        @import("system.zig").entries,
        system_posix_entries,
        @import("datetime.zig").entries,
        @import("pcre.zig").entries,
        @import("output.zig").entries,
        @import("session.zig").entries,
        @import("crypto.zig").entries,
        @import("hash.zig").entries,
        @import("zlib_context.zig").entries,
        @import("serialize.zig").entries,
        @import("pack.zig").entries,
        @import("ini.zig").entries,
        @import("browscap.zig").entries,
        @import("openssl/openssl.zig").entries,
        @import("curl.zig").entries,
        @import("network.zig").entries,
        @import("openssl/xp_ssl.zig").entries,
        @import("simplexml/simplexml.zig").entries,
        @import("xml/xml.zig").entries,
        @import("intl/php_intl.zig").entries,
        @import("bcmath.zig").entries,
        @import("gmp.zig").entries,
        @import("gd.zig").entries,
        @import("libxml/libxml.zig").entries,
        @import("dom/classes.zig").entries,
        pcntl_entries,
        @import("ftp.zig").entries,
        @import("sodium.zig").entries,
        @import("ldap.zig").entries,
        @import("mysqli.zig").entries,
        @import("mail.zig").entries,
        @import("syslog.zig").entries,
        @import("highlight.zig").entries,
        @import("uri.zig").entries,
        @import("image.zig").entries,
        @import("stream_errors.zig").natives,
    };
    @setEvalBranchQuota(10000000);
    inline for (modules) |entries| {
        inline for (entries) |f| {
            const info = @typeInfo(@TypeOf(f[1]));
            const fn_info = if (info == .pointer) @typeInfo(info.pointer.child).@"fn" else info.@"fn";
            if (fn_info.return_type.? != RuntimeError!NativeResult) {
                @compileError("native function must return RuntimeError!NativeResult: " ++ f[0]);
            }
            try map.put(allocator, f[0], comptime stream_errors.wrap(f[0], f[1]));
        }
    }
}

test {
    _ = @import("types.zig");
    _ = @import("math.zig");
    _ = @import("strings.zig");
    _ = @import("mbstring/natives.zig");
    _ = @import("string_ports.zig");
    _ = @import("scanf.zig");
    _ = @import("locale.zig");
    _ = @import("formatted_print.zig");
    _ = @import("arrays.zig");
    _ = @import("array_diff.zig");
    _ = @import("array_sort.zig");
    _ = @import("json.zig");
    _ = @import("filesystem.zig");
    _ = @import("streams.zig");
    _ = @import("stream_filters.zig");
    _ = @import("user_streams.zig");
    _ = @import("http.zig");
    _ = @import("system.zig");
    _ = @import("pcre.zig");
    _ = @import("output.zig");
    _ = @import("testing.zig");
    _ = @import("session.zig");
    _ = @import("crypto.zig");
    _ = @import("crypt.zig");
    _ = @import("hash.zig");
    _ = @import("hash_algos.zig");
    _ = @import("serialize.zig");
    _ = @import("pack.zig");
    _ = @import("ini.zig");
    _ = @import("browscap.zig");
    _ = @import("phar_class.zig");
}
