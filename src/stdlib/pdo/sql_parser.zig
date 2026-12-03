// php's ext/pdo/pdo_sql_parser.re: pdo_parse_params, which finds a query's
// placeholders and either quotes the bound values into it (emulated
// prepares) or rewrites one placeholder style into the other, and the
// default scanner (re2c in php; the same longest-match rules here)
const std = @import("std");
const driver = @import("driver.zig");
const dbh_mod = @import("dbh.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;

const Stmt = driver.Stmt;
const Scanner = driver.Scanner;
const Token = driver.Token;
const RuntimeError = driver.RuntimeError;

const BINDNO_ESCAPED_CHAR: i64 = -1;

// what a scanner rule reads past the token's start: the byte at i, where the
// query's end reads as php's NUL terminator
pub fn at(s: *const Scanner, i: usize) u8 {
    return if (i < s.text.len) s.text[i] else 0;
}

fn isBindChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

// the length of a quoted run starting at s.tok with `quote`, or null when it
// never closes. `doubled` is the default scanner's rule: inside, a quote
// only appears doubled. without it (pdo_sqlite's scanner, whose rule takes
// any byte), the run is the longest one: it ends at the last quote before
// the query's end
pub fn quotedRun(s: *const Scanner, quote: u8, close: u8, doubled: bool) ?usize {
    var i = s.tok + 1;
    if (!doubled) {
        var last: ?usize = null;
        while (at(s, i) != 0) : (i += 1) {
            if (s.text[i] == close) last = i;
        }
        return if (last) |l| l + 1 - s.tok else null;
    }
    _ = quote;
    while (true) {
        const c = at(s, i);
        if (c == 0) return null;
        if (c == close) {
            if (at(s, i + 1) == close) {
                i += 2;
                continue;
            }
            return i + 1 - s.tok;
        }
        i += 1;
    }
}

// COMMENTS: a C comment to its first close, or "--" to the end of the line
pub fn commentRun(s: *const Scanner) ?usize {
    const c0 = at(s, s.tok);
    const c1 = at(s, s.tok + 1);
    if (c0 == '-' and c1 == '-') {
        var i = s.tok + 2;
        while (at(s, i) != 0 and at(s, i) != '\n') i += 1;
        return i - s.tok;
    }
    if (c0 == '/' and c1 == '*') {
        var i = s.tok + 2;
        while (at(s, i) != 0) : (i += 1) {
            if (at(s, i) == '*' and at(s, i + 1) == '/') return i + 2 - s.tok;
        }
        return null;
    }
    return null;
}

// the rules every scanner shares after its quoting: MULTICHAR, BINDCHR,
// QUESTION, a lone special byte, COMMENTS, and a run of other bytes
pub fn commonRules(s: *Scanner, specials: []const u8) Token {
    const c = at(s, s.tok);
    // MULTICHAR beats a lone special byte
    if (c == ':' or c == '?') {
        var n: usize = 1;
        while (at(s, s.tok + n) == c) n += 1;
        if (n >= 2) {
            s.cur = s.tok + n;
            return .text;
        }
    }
    if (c == ':' and isBindChar(at(s, s.tok + 1))) {
        var n: usize = 1;
        while (isBindChar(at(s, s.tok + n))) n += 1;
        s.cur = s.tok + n;
        return .bind;
    }
    if (c == '?') {
        s.cur = s.tok + 1;
        return .bind_pos;
    }
    if (std.mem.indexOfScalar(u8, specials, c) != null) {
        if (commentRun(s)) |n| if (n > 1) {
            s.cur = s.tok + n;
            return .text;
        };
        s.cur = s.tok + 1;
        return .text;
    }
    var n: usize = 0;
    while (true) {
        const b = at(s, s.tok + n);
        if (b == 0 or std.mem.indexOfScalar(u8, specials, b) != null) break;
        n += 1;
    }
    s.cur = s.tok + n;
    return .text;
}

fn defaultScanner(s: *Scanner) Token {
    s.tok = s.cur;
    // YYFILL: the cursor at the terminator ends the scan
    if (s.cur >= s.text.len) return .eoi;
    const c = s.text[s.cur];
    if (c == '"' or c == '\'') {
        if (quotedRun(s, c, c, true)) |n| {
            s.cur = s.tok + n;
            return .text;
        }
    }
    return commonRules(s, ":?\"'/-");
}

const Placeholder = struct {
    pos: usize,
    len: usize,
    // the text that replaces it, owned (or borrowed when not owned)
    quoted: ?[]const u8 = null,
    owned: bool = false,
    bindno: i64,
};

// 1: rewritten into out (the caller frees it), 0: nothing to change,
// -1: an error was raised
pub fn parseParams(ctx: *NativeContext, stmt: *Stmt, inquery: []const u8, out: *?[]u8) RuntimeError!i32 {
    const a = ctx.allocator;
    const dbh = stmt.dbh.?;
    const scan = dbh.methods.?.scanner orelse &defaultScanner;
    var s: Scanner = .{ .text = inquery };
    var placeholders: std.ArrayListUnmanaged(Placeholder) = .empty;
    defer {
        for (placeholders.items) |p| if (p.owned) a.free(p.quoted.?);
        placeholders.deinit(a);
    }
    var bindno: i64 = 0;
    var escapes: usize = 0;
    var query_type: u2 = driver.PLACEHOLDER_NONE;
    var custom_quote: ?struct { pos: usize, len: usize } = null;

    // phase 1: look for args
    while (true) {
        const t = scan(&s);
        if (t == .eoi) break;
        var take = false;
        if (custom_quote) |cq| {
            if (t == .custom_quote and cq.len == s.cur - s.tok and std.mem.eql(u8, inquery[s.tok..s.cur], inquery[cq.pos .. cq.pos + cq.len])) {
                custom_quote = null;
            } else if (t == .escaped_question) {
                try dbh_mod.docref(ctx, vm_mod.VM.E_DEPRECATED, "Escaping question marks inside dollar quoted strings is not required anymore and is deprecated", .{});
                take = true;
            }
            if (!take) continue;
        } else if (t == .custom_quote) {
            custom_quote = .{ .pos = s.tok, .len = s.cur - s.tok };
            continue;
        } else if (t == .bind or t == .bind_pos or t == .escaped_question) {
            if (t == .escaped_question and stmt.supports_placeholders == driver.PLACEHOLDER_POSITIONAL) continue;
            if (t == .bind) {
                const len = s.cur - s.tok;
                if (s.cur - len > 0 and std.ascii.isAlphanumeric(inquery[s.cur - len - 1])) continue;
                query_type |= driver.PLACEHOLDER_NAMED;
            } else if (t == .bind_pos) {
                query_type |= driver.PLACEHOLDER_POSITIONAL;
            }
            take = true;
        }
        if (!take) continue;
        var plc: Placeholder = .{ .pos = s.tok, .len = s.cur - s.tok, .bindno = 0 };
        if (t == .escaped_question) {
            plc.bindno = BINDNO_ESCAPED_CHAR;
            plc.quoted = "?";
            escapes += 1;
        } else {
            plc.bindno = bindno;
            bindno += 1;
        }
        try placeholders.append(a, plc);
    }

    // did the query make sense to me?
    if (query_type == driver.PLACEHOLDER_NAMED | driver.PLACEHOLDER_POSITIONAL) {
        try dbh_mod.raiseImplError(ctx, dbh, stmt, "HY093", "mixed named and positional parameters");
        return -1;
    }

    const params = stmt.bound_params;
    var safe = false;
    if (stmt.supports_placeholders == driver.PLACEHOLDER_NONE and params != null and bindno != @as(i64, @intCast(params.?.count()))) {
        // extra bit of validation for instances when same params are bound more than once
        if (query_type != driver.PLACEHOLDER_POSITIONAL and bindno > @as(i64, @intCast(params.?.count()))) {
            var ok = true;
            for (placeholders.items) |p| {
                if (params.?.find(.{ .name = inquery[p.pos .. p.pos + p.len] }) == null) {
                    ok = false;
                    break;
                }
            }
            safe = ok;
        }
        if (!safe) {
            try dbh_mod.raiseImplError(ctx, dbh, stmt, "HY093", "number of bound variables does not match number of tokens");
            return -1;
        }
    }

    if (placeholders.items.len == 0) return 0;

    if (!safe and stmt.supports_placeholders == query_type and stmt.named_rewrite_template == null) {
        // query matches native syntax
        if (escapes > 0) {
            out.* = try rewrite(ctx, inquery, placeholders.items);
            return 1;
        }
        return 0;
    }

    if (!safe and query_type == driver.PLACEHOLDER_NAMED and stmt.named_rewrite_template != null) {
        // pretend the query was positional so the named rewrite below runs
        query_type = driver.PLACEHOLDER_POSITIONAL;
    }

    if (stmt.supports_placeholders == driver.PLACEHOLDER_NONE) {
        // query generation: quote all the values
        if (params) |ps| for (placeholders.items) |*plc| {
            if (plc.bindno == BINDNO_ESCAPED_CHAR) continue;
            if (query_type == driver.PLACEHOLDER_NONE) continue;
            const param = if (query_type == driver.PLACEHOLDER_POSITIONAL)
                ps.find(.{ .int = plc.bindno })
            else
                ps.find(.{ .name = inquery[plc.pos .. plc.pos + plc.len] });
            const p = param orelse {
                try dbh_mod.raiseImplError(ctx, dbh, stmt, "HY093", "parameter was not defined");
                return -1;
            };
            const parameter = p.value();
            if (dbh.methods.?.quoter) |quoter| {
                var param_type = p.param_type;
                // assume all types are nullable
                if (parameter == .null) param_type = driver.PARAM_NULL;
                switch (param_type) {
                    driver.PARAM_BOOL => plc.quoted = if (parameter.isTruthy()) "1" else "0",
                    driver.PARAM_INT => {
                        plc.quoted = try std.fmt.allocPrint(a, "{d}", .{Value.toInt(parameter)});
                        plc.owned = true;
                    },
                    driver.PARAM_NULL => plc.quoted = "NULL",
                    else => {
                        const buf = try dbh_mod.valueToString(ctx, parameter) orelse {
                            stmt.error_code = dbh.error_code;
                            return -1;
                        };
                        defer a.free(buf);
                        const q = try quoter(ctx, dbh, buf, param_type) orelse {
                            stmt.error_code = dbh.error_code;
                            return -1;
                        };
                        plc.quoted = q;
                        plc.owned = true;
                    },
                }
            } else {
                plc.quoted = if (parameter == .string) parameter.string.bytes() else "";
            }
        };
        out.* = try rewrite(ctx, inquery, placeholders.items);
        return 1;
    } else if (query_type == driver.PLACEHOLDER_POSITIONAL) {
        // rewrite ? to :pdoX
        const tmpl = stmt.named_rewrite_template orelse ":pdo";
        var bind_no: usize = 1;
        const map = try ensureMap(ctx, stmt);
        for (placeholders.items) |*plc| {
            if (plc.bindno == BINDNO_ESCAPED_CHAR) continue;
            const name = inquery[plc.pos .. plc.pos + plc.len];
            var skip_map = false;
            if (!std.mem.eql(u8, name, "?") and map.by_name.get(name) != null) {
                plc.quoted = try a.dupe(u8, map.by_name.get(name).?);
                skip_map = true;
            } else {
                plc.quoted = try std.fmt.allocPrint(a, "{s}{d}", .{ templatePrefix(tmpl), bind_no });
                bind_no += 1;
            }
            plc.owned = true;
            if (!skip_map and stmt.named_rewrite_template != null) {
                const gop = try map.by_name.getOrPut(a, name);
                if (gop.found_existing) a.free(gop.value_ptr.*) else gop.key_ptr.* = try a.dupe(u8, name);
                gop.value_ptr.* = try a.dupe(u8, plc.quoted.?);
            }
            const gop = try map.by_index.getOrPut(a, plc.bindno);
            if (gop.found_existing) a.free(gop.value_ptr.*);
            gop.value_ptr.* = try a.dupe(u8, plc.quoted.?);
        }
        out.* = try rewrite(ctx, inquery, placeholders.items);
        return 1;
    } else {
        // rewrite :name to ?
        const map = try ensureMap(ctx, stmt);
        for (placeholders.items) |*plc| {
            const gop = try map.by_index.getOrPut(a, plc.bindno);
            if (gop.found_existing) a.free(gop.value_ptr.*);
            gop.value_ptr.* = try a.dupe(u8, inquery[plc.pos .. plc.pos + plc.len]);
            plc.quoted = "?";
        }
        out.* = try rewrite(ctx, inquery, placeholders.items);
        return 1;
    }
}

// a driver's template is a printf format ending in %d; the part before it
fn templatePrefix(tmpl: []const u8) []const u8 {
    if (std.mem.indexOf(u8, tmpl, "%d")) |i| return tmpl[0..i];
    return tmpl;
}

fn ensureMap(ctx: *NativeContext, stmt: *Stmt) RuntimeError!*driver.ParamMap {
    if (stmt.bound_param_map) |m| return m;
    const m = try ctx.vm.allocator.create(driver.ParamMap);
    m.* = .{};
    stmt.bound_param_map = m;
    return m;
}

fn rewrite(ctx: *NativeContext, inquery: []const u8, placeholders: []const Placeholder) RuntimeError![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(ctx.allocator);
    var ptr: usize = 0;
    for (placeholders) |plc| {
        try buf.appendSlice(ctx.allocator, inquery[ptr..plc.pos]);
        if (plc.quoted) |q| try buf.appendSlice(ctx.allocator, q) else try buf.appendSlice(ctx.allocator, inquery[plc.pos .. plc.pos + plc.len]);
        ptr = plc.pos + plc.len;
    }
    try buf.appendSlice(ctx.allocator, inquery[ptr..]);
    return buf.toOwnedSlice(ctx.allocator);
}
