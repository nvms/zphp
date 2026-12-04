// php's ext/dom/domexception.c: DOMException with its codes, or a warning
// when the document's strictErrorChecking is off

const std = @import("std");
const vm_mod = @import("../../runtime/vm.zig");
const libxml = @import("../libxml/libxml.zig");
const NativeContext = vm_mod.NativeContext;
const RuntimeError = vm_mod.RuntimeError;

pub const ErrorCode = enum(i64) {
    none = -1,
    php = 0,
    index_size = 1,
    domstring_size = 2,
    hierarchy_request = 3,
    wrong_document = 4,
    invalid_character = 5,
    no_data_allowed = 6,
    no_modification_allowed = 7,
    not_found = 8,
    not_supported = 9,
    inuse_attribute = 10,
    invalid_state = 11,
    syntax = 12,
    invalid_modification = 13,
    namespace = 14,
    invalid_access = 15,
    validation = 16,

    pub fn message(self: ErrorCode) []const u8 {
        return switch (self) {
            .index_size => "Index Size Error",
            .domstring_size => "DOM String Size Error",
            .hierarchy_request => "Hierarchy Request Error",
            .wrong_document => "Wrong Document Error",
            .invalid_character => "Invalid Character Error",
            .no_data_allowed => "No Data Allowed Error",
            .no_modification_allowed => "No Modification Allowed Error",
            .not_found => "Not Found Error",
            .not_supported => "Not Supported Error",
            .inuse_attribute => "In Use Attribute Error",
            .invalid_state => "Invalid State Error",
            .syntax => "Syntax Error",
            .invalid_modification => "Invalid Modification Error",
            .namespace => "Namespace Error",
            .invalid_access => "Invalid Access Error",
            .validation => "Validation Error",
            else => "Unhandled Error",
        };
    }
};

// php_dom_throw_error_with_message: an exception that stays pending, or a
// warning (which may itself throw)
pub fn throwErrorWithMessage(ctx: *NativeContext, code: ErrorCode, msg: []const u8, strict: bool) RuntimeError!void {
    if (strict) {
        try ctx.vm.setPendingException("DOMException", msg);
        try ctx.vm.pending_exception.?.object.set(ctx.allocator, "code", .{ .int = @backingInt(code) });
        return;
    }
    try libxml.issueError(ctx.vm, libxml.E_WARNING, msg);
}

// php_dom_throw_error
pub fn throwError(ctx: *NativeContext, code: ErrorCode, strict: bool) RuntimeError!void {
    return throwErrorWithMessage(ctx, code, code.message(), strict);
}
