// a port of php 8.6.0's libbcmath (ext/bcmath/libbcmath/src): arbitrary
// precision decimals as one digit (0-9) per byte, with the BC_VECTOR fast
// paths that work on eight digits per u64 word. function names follow the
// C ones; a result is always a new number the caller frees, where the C
// code writes through an out pointer and frees the old value
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Sign = enum(u1) { plus, minus };

pub const Num = struct {
    // digits before the decimal point
    n_len: usize,
    // digits after it
    n_scale: usize,
    // the digits are mem[off..][0 .. n_len + n_scale]; _bc_rm_leading_zeros
    // moves off forward
    mem: []u8,
    off: usize = 0,
    refs: u32 = 1,
    sign: Sign = .plus,
    // the shared one and two: never freed, never handed out
    static: bool = false,

    pub fn digits(self: *const Num) []u8 {
        return self.mem[self.off..][0 .. self.n_len + self.n_scale];
    }

    // the digits from the first one, as far as the allocation goes (the
    // C code reads past n_len + n_scale in a few places it knows are there)
    fn raw(self: *const Num) []u8 {
        return self.mem[self.off..];
    }
};

// BC_VECTOR on 64-bit platforms
const Vec = u64;
const VECTOR_SIZE = 8;
const BOUNDARY: Vec = 100_000_000;
const NO_OVERFLOW_ADD_COUNT: usize = std.math.maxInt(Vec) / (BOUNDARY * BOUNDARY);
const POW_10_LUT = [9]Vec{ 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000 };

fn swarRepeat(x: u8) u64 {
    return 0x0101010101010101 *% @as(u64, x);
}

fn arrSizeFromLen(len: usize) usize {
    return (len + VECTOR_SIZE - 1) / VECTOR_SIZE;
}

var one_digit = [1]u8{1};
var two_digit = [1]u8{2};
var one_num = Num{ .n_len = 1, .n_scale = 0, .mem = &one_digit, .static = true };
var two_num = Num{ .n_len = 1, .n_scale = 0, .mem = &two_digit, .static = true };

// BCG(_one_) and BCG(_two_) as operands
pub fn one() *Num {
    return &one_num;
}

pub fn two() *Num {
    return &two_num;
}

// ---------------------------------------------------------------- init.c

pub fn newNumNonzeroed(a: Allocator, length: usize, scale: usize) Allocator.Error!*Num {
    const total = std.math.add(usize, length, scale) catch return error.OutOfMemory;
    const mem = try a.alloc(u8, @max(total, 1));
    errdefer a.free(mem);
    const n = try a.create(Num);
    n.* = .{ .n_len = length, .n_scale = scale, .mem = mem };
    return n;
}

pub fn newNum(a: Allocator, length: usize, scale: usize) Allocator.Error!*Num {
    const n = try newNumNonzeroed(a, length, scale);
    @memset(n.mem, 0);
    return n;
}

pub fn freeNum(a: Allocator, n: *Num) void {
    if (n.static) return;
    n.refs -= 1;
    if (n.refs == 0) {
        a.free(n.mem);
        a.destroy(n);
    }
}

// bc_copy_num: another reference to the same number
pub fn copyNum(a: Allocator, n: *Num) Allocator.Error!*Num {
    if (n.static) {
        const c = try newNumNonzeroed(a, n.n_len, n.n_scale);
        @memcpy(c.mem[0 .. n.n_len + n.n_scale], n.digits());
        c.sign = n.sign;
        return c;
    }
    n.refs += 1;
    return n;
}

// bc_copy_num(BCG(_zero_)), as a number of its own
pub fn zero(a: Allocator) Allocator.Error!*Num {
    return newNum(a, 1, 0);
}

pub fn newOne(a: Allocator) Allocator.Error!*Num {
    const n = try newNum(a, 1, 0);
    n.mem[0] = 1;
    return n;
}

// ---------------------------------------------------------------- convert.c

// bc_partial_convert_to_vector: the value of the `len` digits ending at `end`
fn partialConvertToVector(d: []const u8, end: usize, len: usize) Vec {
    var num: Vec = 0;
    for (d[end - len .. end]) |c| num = num * 10 + c;
    return num;
}

// bc_convert_to_vector: the digits in d, least significant word first
fn convertToVector(out: []Vec, d: []const u8) void {
    var end = d.len;
    var i: usize = 0;
    while (end > 0) : (i += 1) {
        const len = @min(VECTOR_SIZE, end);
        out[i] = partialConvertToVector(d, end, len);
        end -= len;
    }
}

fn convertToVectorWithZeroPad(out: []Vec, d: []const u8, zeros_in: usize) void {
    var zeros = zeros_in;
    var k: usize = 0;
    var nlen = d.len;
    while (zeros >= VECTOR_SIZE) {
        out[k] = 0;
        k += 1;
        zeros -= VECTOR_SIZE;
    }
    if (zeros > 0) {
        out[k] = 0;
        var base = POW_10_LUT[zeros];
        const len_to_write = @min(VECTOR_SIZE - zeros, nlen);
        for (0..len_to_write) |_| {
            nlen -= 1;
            out[k] += d[nlen] * base;
            base *= 10;
        }
        k += 1;
    }
    if (nlen == 0) return;
    convertToVector(out[k..], d[0..nlen]);
}

// bc_convert_vector_to_char: every word but the last is eight digits; the
// last fills what is left of `out` from the end, carry and leading zeros
fn convertVectorToChar(vec: []const Vec, out: []u8) void {
    var e = out.len;
    var i: usize = 0;
    while (i + 1 < vec.len) : (i += 1) {
        var w = vec[i];
        for (0..8) |_| {
            e -= 1;
            out[e] = @intCast(w % 10);
            w /= 10;
        }
    }
    var last = vec[i];
    while (e > 0) {
        e -= 1;
        out[e] = @intCast(last % 10);
        last /= 10;
    }
}

// ---------------------------------------------------------------- str2num.c

fn charAt(s: []const u8, i: usize) u8 {
    return if (i < s.len) s[i] else 0;
}

fn countDigits(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
    return i;
}

fn skipZeroReverse(s: []const u8, scanner_in: usize, stop: usize) usize {
    var scanner = scanner_in;
    while (scanner > stop and s[scanner - 1] == '0') scanner -= 1;
    return scanner;
}

// bc_str2num: null when the string is not a well-formed number. full_scale
// gets the count of fractional digits as written
pub fn str2num(a: Allocator, str: []const u8, scale: usize, full_scale: ?*usize, auto_scale: bool) Allocator.Error!?*Num {
    var str_scale: usize = 0;
    var ptr: usize = 0;
    var fractional_ptr: usize = 0;
    var fractional_end: usize = 0;

    if (charAt(str, ptr) == '+' or charAt(str, ptr) == '-') ptr += 1;
    while (charAt(str, ptr) == '0') ptr += 1;
    const integer_ptr = ptr;
    ptr = countDigits(str, ptr);
    var digit_count = ptr - integer_ptr;
    const has_point = charAt(str, ptr) == '.';

    if (!has_point and ptr != str.len) return null;

    if (has_point) {
        fractional_ptr = ptr + 1;
        fractional_end = fractional_ptr;
        if (fractional_ptr == str.len) {
            if (full_scale) |fs| fs.* = 0;
        } else {
            fractional_end = countDigits(str, fractional_ptr);
            if (fractional_end != str.len) return null;
            if (full_scale) |fs| fs.* = fractional_end - fractional_ptr;
            fractional_end = skipZeroReverse(str, fractional_end, fractional_ptr);
            str_scale = fractional_end - fractional_ptr;
            if (str_scale > scale and !auto_scale) {
                fractional_end -= str_scale - scale;
                str_scale = scale;
                if (str_scale > 0) {
                    const new_end = skipZeroReverse(str, fractional_end, fractional_ptr);
                    str_scale -= fractional_end - new_end;
                    fractional_end = new_end;
                }
            }
        }
    } else if (full_scale) |fs| fs.* = 0;

    if (digit_count + str_scale == 0) return try zero(a);

    var zero_int = false;
    if (digit_count == 0) {
        zero_int = true;
        digit_count = 1;
    }
    const num = try newNumNonzeroed(a, digit_count, str_scale);
    num.sign = if (charAt(str, 0) == '-') .minus else .plus;
    const out = num.mem;
    var n: usize = 0;
    if (zero_int) {
        out[0] = 0;
        n = 1;
    } else {
        for (str[integer_ptr .. integer_ptr + digit_count]) |c| {
            out[n] = c ^ '0';
            n += 1;
        }
    }
    if (str_scale > 0) {
        for (str[fractional_ptr..fractional_end]) |c| {
            out[n] = c ^ '0';
            n += 1;
        }
    }
    return num;
}

// ---------------------------------------------------------------- num2str.c

// bc_num2str_ex: the caller owns the text
pub fn num2str(a: Allocator, num: *const Num, scale: usize) Allocator.Error![]u8 {
    const min_scale = @min(num.n_scale, scale);
    const signch = num.sign != .plus and !isZeroForScale(num, min_scale);
    const len = std.math.add(usize, num.n_len + @intFromBool(signch), if (scale > 0) std.math.add(usize, scale, 1) catch return error.OutOfMemory else 0) catch return error.OutOfMemory;
    const out = try a.alloc(u8, len);
    var s: usize = 0;
    if (signch) {
        out[0] = '-';
        s = 1;
    }
    const d = num.raw();
    for (d[0..num.n_len]) |c| {
        out[s] = c ^ '0';
        s += 1;
    }
    if (scale > 0) {
        out[s] = '.';
        s += 1;
        for (d[num.n_len..][0..min_scale]) |c| {
            out[s] = c ^ '0';
            s += 1;
        }
        @memset(out[s..], '0');
    }
    return out;
}

// ---------------------------------------------------------------- long2num.c, int2num.c, num2long.c

pub fn long2num(a: Allocator, lval_in: i64) Allocator.Error!*Num {
    if (lval_in == 0) return zero(a);
    const negative = lval_in < 0;
    var mag: u64 = @abs(lval_in);
    var tmp = mag;
    var len: usize = 0;
    while (tmp > 0) : (tmp /= 10) len += 1;
    const num = try newNumNonzeroed(a, len, 0);
    var i = len;
    while (i > 0) {
        i -= 1;
        num.mem[i] = @intCast(mag % 10);
        mag /= 10;
    }
    num.sign = if (negative) .minus else .plus;
    return num;
}

pub fn int2num(a: Allocator, val: i64) Allocator.Error!*Num {
    if (val == 0) return zero(a);
    return long2num(a, val);
}

// bc_num2long: the integer part, or 0 when it does not fit a long
pub fn num2long(num: *const Num) i64 {
    var val: i64 = 0;
    for (num.raw()[0..num.n_len]) |n| {
        if (val > @divTrunc(std.math.maxInt(i64), 10)) return 0;
        val *= 10;
        if (val > std.math.maxInt(i64) - @as(i64, n)) return 0;
        val += n;
    }
    return if (num.sign == .plus) val else -val;
}

// ---------------------------------------------------------------- compare.c

pub const EQUAL: i32 = 0;
pub const LEFT_GREATER: i32 = 1;
pub const RIGHT_GREATER: i32 = -1;

fn compareResult(left_abs_greater: bool, use_sign: bool, left_sign: Sign) i32 {
    if (left_abs_greater) {
        return if (!use_sign or left_sign == .plus) LEFT_GREATER else RIGHT_GREATER;
    }
    return if (!use_sign or left_sign == .plus) RIGHT_GREATER else LEFT_GREATER;
}

pub fn doCompare(n1: *const Num, n2: *const Num, scale: usize, use_sign: bool) i32 {
    if (use_sign and n1.sign != n2.sign) {
        // scale and n_scale differ only for Number objects given an
        // explicit scale: 0.00 <=> -0.00
        if ((n1.n_scale > scale or n2.n_scale > scale) and n1.n_len == 1 and n2.n_len == 1 and
            n1.raw()[0] == 0 and n2.raw()[0] == 0 and isZeroForScale(n1, scale) and isZeroForScale(n2, scale))
        {
            return EQUAL;
        }
        return if (n1.sign == .plus) LEFT_GREATER else RIGHT_GREATER;
    }

    if (n1.n_len != n2.n_len) return compareResult(n1.n_len > n2.n_len, use_sign, n1.sign);

    const n1_scale = @min(n1.n_scale, scale);
    const n2_scale = @min(n2.n_scale, scale);
    const count = n1.n_len + @min(n1_scale, n2_scale);
    const d1 = n1.raw();
    const d2 = n2.raw();
    if (std.mem.indexOfDiff(u8, d1[0..count], d2[0..count])) |i| {
        return compareResult(d1[i] > d2[i], use_sign, n1.sign);
    }

    if (n1_scale > n2_scale) {
        for (d1[count .. count + n1_scale - n2_scale]) |c| if (c != 0) {
            return if (!use_sign or n1.sign == .plus) LEFT_GREATER else RIGHT_GREATER;
        };
    } else if (n2_scale > n1_scale) {
        for (d2[count .. count + n2_scale - n1_scale]) |c| if (c != 0) {
            return if (!use_sign or n1.sign == .plus) RIGHT_GREATER else LEFT_GREATER;
        };
    }
    return EQUAL;
}

pub fn compare(n1: *const Num, n2: *const Num, scale: usize) i32 {
    return doCompare(n1, n2, scale, true);
}

// ---------------------------------------------------------------- zero.c, nearzero.c, neg.c, rmzero.c

pub fn isZeroForScale(num: *const Num, scale_in: usize) bool {
    const scale = @min(scale_in, num.n_scale);
    for (num.raw()[0 .. num.n_len + scale]) |c| if (c != 0) return false;
    return true;
}

pub fn isZero(num: *const Num) bool {
    return isZeroForScale(num, num.n_scale);
}

// all digits up to scale are 0 but perhaps a final 1
pub fn isNearZero(num: *const Num, scale_in: usize) bool {
    const scale = @min(scale_in, num.n_scale);
    const d = num.raw()[0 .. num.n_len + scale];
    var count = d.len;
    var i: usize = 0;
    while (count > 0 and d[i] == 0) {
        count -= 1;
        i += 1;
    }
    return count == 0 or (count == 1 and d[i] == 1);
}

pub fn isNeg(num: *const Num) bool {
    return num.sign == .minus;
}

pub fn rmLeadingZeros(num: *Num) void {
    while (num.mem[num.off] == 0 and num.n_len > 1) {
        num.off += 1;
        num.n_len -= 1;
    }
}

pub fn rmTrailingZeros(num: *Num) void {
    if (num.n_scale == 0) return;
    const d = num.raw();
    var end = num.n_len + num.n_scale;
    while (num.n_scale > 0 and d[end - 1] == 0) {
        num.n_scale -= 1;
        end -= 1;
    }
}

// ---------------------------------------------------------------- doaddsub.c

fn loadBig(d: []const u8, at: usize) u64 {
    return std.mem.readInt(u64, d[at..][0..8], .big);
}

fn storeBig(d: []u8, at: usize, v: u64) void {
    std.mem.writeInt(u64, d[at..][0..8], v, .big);
}

// |n1| + |n2|
pub fn doAdd(a: Allocator, n1: *const Num, n2: *const Num) Allocator.Error!*Num {
    const sum_len = @max(n1.n_len, n2.n_len) + 1;
    const sum_scale = @max(n1.n_scale, n2.n_scale);
    const min_len = @min(n1.n_len, n2.n_len);
    const min_scale = @min(n1.n_scale, n2.n_scale);
    const min_bytes = min_len + min_scale;

    const sum = try newNumNonzeroed(a, sum_len, sum_scale);
    const v1 = n1.raw();
    const v2 = n2.raw();
    const s = sum.mem;
    var p1 = n1.n_len + n1.n_scale;
    var p2 = n2.n_len + n2.n_scale;
    var ps = sum_len + sum_scale;

    if (n1.n_scale != min_scale) {
        for (0..n1.n_scale - min_scale) |_| {
            ps -= 1;
            p1 -= 1;
            s[ps] = v1[p1];
        }
    } else {
        for (0..n2.n_scale - min_scale) |_| {
            ps -= 1;
            p2 -= 1;
            s[ps] = v2[p2];
        }
    }

    var count: usize = 0;
    var carry: u64 = 0;
    while (count + 8 <= min_bytes) : (count += 8) {
        ps -= 8;
        p1 -= 8;
        p2 -= 8;
        var b1 = loadBig(v1, p1);
        const b2 = loadBig(v2, p2);
        // each byte overflows past 9 into its top bit: add 0xF6 so a carry
        // clears it, then take 0xF6 back from the bytes that kept it
        b1 = b1 +% (swarRepeat(0xF6) +% b2 +% carry);
        carry = @intFromBool(b1 & (@as(u64, 1) << 63) == 0);
        const sum_mask = ((b1 & swarRepeat(0x80)) >> 7) *% 0xF6;
        b1 -%= sum_mask;
        storeBig(s, ps, b1);
    }
    while (count < min_bytes) : (count += 1) {
        p1 -= 1;
        p2 -= 1;
        ps -= 1;
        var v: u8 = v1[p1] + v2[p2] + @as(u8, @intCast(carry));
        if (v >= 10) {
            v -= 10;
            carry = 1;
        } else carry = 0;
        s[ps] = v;
    }

    if (n1.n_len != n2.n_len) {
        const longer = if (n2.n_len > n1.n_len) v2 else v1;
        var pl = if (n2.n_len > n1.n_len) p2 else p1;
        var left = sum_len - min_len;
        while (left > 1) : (left -= 1) {
            pl -= 1;
            ps -= 1;
            var v: u8 = longer[pl] + @as(u8, @intCast(carry));
            if (v >= 10) {
                v -= 10;
                carry = 1;
            } else carry = 0;
            s[ps] = v;
        }
    }
    ps -= 1;
    s[ps] = @intCast(carry);

    rmLeadingZeros(sum);
    return sum;
}

// |n1| - |n2|, with |n1| the larger
pub fn doSub(a: Allocator, n1: *const Num, n2: *const Num) Allocator.Error!*Num {
    const diff_len = if (n1.n_len >= n2.n_len) n1.n_len else n2.n_len;
    const diff_scale = @max(n1.n_scale, n2.n_scale);
    const min_len = if (n1.n_len >= n2.n_len) n2.n_len else n1.n_len;
    const min_scale = @min(n1.n_scale, n2.n_scale);
    const min_bytes = min_len + min_scale;

    const diff = try newNumNonzeroed(a, diff_len, diff_scale);
    const v1 = n1.raw();
    const v2 = n2.raw();
    const s = diff.mem;
    var p1 = n1.n_len + n1.n_scale;
    var p2 = n2.n_len + n2.n_scale;
    var ps = diff_len + diff_scale;
    var borrow: u64 = 0;

    if (n1.n_scale != min_scale) {
        for (0..n1.n_scale - min_scale) |_| {
            ps -= 1;
            p1 -= 1;
            s[ps] = v1[p1];
        }
    } else {
        for (0..n2.n_scale - min_scale) |_| {
            p2 -= 1;
            ps -= 1;
            var val: i32 = -@as(i32, v2[p2]) - @as(i32, @intCast(borrow));
            if (val < 0) {
                val += 10;
                borrow = 1;
            } else borrow = 0;
            s[ps] = @intCast(val);
        }
    }

    var count: usize = 0;
    while (count + 8 <= min_bytes) : (count += 8) {
        ps -= 8;
        p1 -= 8;
        p2 -= 8;
        var b1 = loadBig(v1, p1);
        const b2 = loadBig(v2, p2);
        b1 -%= b2 +% borrow;
        // a byte that borrowed has its top bit set and six too many in its
        // low nibble
        const tmp_borrow: u64 = b1 >> 63;
        const borrow_mask = ((b1 & swarRepeat(0x80)) >> 7) *% 0x06;
        b1 = (b1 & swarRepeat(0x0F)) -% borrow_mask;
        storeBig(s, ps, b1);
        borrow = tmp_borrow;
    }
    while (count < min_bytes) : (count += 1) {
        p1 -= 1;
        p2 -= 1;
        ps -= 1;
        var val: i32 = @as(i32, v1[p1]) - @as(i32, v2[p2]) - @as(i32, @intCast(borrow));
        if (val < 0) {
            val += 10;
            borrow = 1;
        } else borrow = 0;
        s[ps] = @intCast(val);
    }

    if (diff_len != min_len) {
        for (0..diff_len - min_len) |_| {
            p1 -= 1;
            ps -= 1;
            var val: i32 = @as(i32, v1[p1]) - @as(i32, @intCast(borrow));
            if (val < 0) {
                val += 10;
                borrow = 1;
            } else borrow = 0;
            s[ps] = @intCast(val);
        }
    }

    rmLeadingZeros(diff);
    return diff;
}

// ---------------------------------------------------------------- add.c, sub.c

pub fn add(a: Allocator, n1: *const Num, n2: *const Num, scale_min: usize) Allocator.Error!*Num {
    if (n1.sign == n2.sign) {
        const sum = try doAdd(a, n1, n2);
        sum.sign = n1.sign;
        return sum;
    }
    switch (doCompare(n1, n2, scale_min, false)) {
        RIGHT_GREATER => {
            const sum = try doSub(a, n2, n1);
            sum.sign = n2.sign;
            return sum;
        },
        EQUAL => return newNum(a, 1, @max(scale_min, @max(n1.n_scale, n2.n_scale))),
        else => {
            const sum = try doSub(a, n1, n2);
            sum.sign = n1.sign;
            return sum;
        },
    }
}

pub fn sub(a: Allocator, n1: *const Num, n2: *const Num, scale_min: usize) Allocator.Error!*Num {
    if (n1.sign != n2.sign) {
        const diff = try doAdd(a, n1, n2);
        diff.sign = n1.sign;
        return diff;
    }
    switch (doCompare(n1, n2, scale_min, false)) {
        RIGHT_GREATER => {
            const diff = try doSub(a, n2, n1);
            diff.sign = if (n2.sign == .plus) .minus else .plus;
            return diff;
        },
        EQUAL => return newNum(a, 1, @max(scale_min, @max(n1.n_scale, n2.n_scale))),
        else => {
            const diff = try doSub(a, n1, n2);
            diff.sign = n1.sign;
            return diff;
        },
    }
}

// ---------------------------------------------------------------- recmul.c

fn mulCarryCalc(prod: []Vec) void {
    for (0..prod.len - 1) |i| {
        prod[i + 1] += prod[i] / BOUNDARY;
        prod[i] %= BOUNDARY;
    }
}

fn fastMul(a: Allocator, n1: *const Num, n1len: usize, n2: *const Num, n2len: usize) Allocator.Error!*Num {
    const v1 = partialConvertToVector(n1.raw(), n1len, n1len);
    const v2 = partialConvertToVector(n2.raw(), n2len, n2len);
    var prod_vector = v1 * v2;
    const prodlen = n1len + n2len;
    const prod = try newNumNonzeroed(a, prodlen, 0);
    var e = prodlen;
    while (e > 0) {
        e -= 1;
        prod.mem[e] = @intCast(prod_vector % 10);
        prod_vector /= 10;
    }
    return prod;
}

fn standardVectorMul(n1: []const Vec, n2: []const Vec, prod: []Vec) void {
    @memset(prod, 0);
    var count: usize = 0;
    for (n1, 0..) |x, i| {
        // the sums could overflow past this many rounds: carry first
        if (count >= NO_OVERFLOW_ADD_COUNT) {
            mulCarryCalc(prod);
            count = 0;
        }
        count += 1;
        for (n2, 0..) |y, j| prod[i + j] += x * y;
    }
    mulCarryCalc(prod);
}

fn standardMul(a: Allocator, n1: *const Num, n1len: usize, n2: *const Num, n2len: usize) Allocator.Error!*Num {
    const prodlen = n1len + n2len;
    const n1_arr = arrSizeFromLen(n1len);
    const n2_arr = arrSizeFromLen(n2len);
    const prod_arr = arrSizeFromLen(prodlen);
    const buf = try a.alloc(Vec, n1_arr + n2_arr + prod_arr);
    defer a.free(buf);
    const n1v = buf[0..n1_arr];
    const n2v = buf[n1_arr..][0..n2_arr];
    const pv = buf[n1_arr + n2_arr ..][0..prod_arr];
    convertToVector(n1v, n1.raw()[0..n1len]);
    convertToVector(n2v, n2.raw()[0..n2len]);
    standardVectorMul(n1v, n2v, pv);
    const prod = try newNumNonzeroed(a, prodlen, 0);
    convertVectorToChar(pv, prod.mem[0..prodlen]);
    return prod;
}

pub fn multiply(a: Allocator, n1: *const Num, n2: *const Num, scale: usize) Allocator.Error!*Num {
    const len1 = n1.n_len + n1.n_scale;
    const len2 = n2.n_len + n2.n_scale;
    const full_scale = n1.n_scale + n2.n_scale;
    const prod_scale = @min(full_scale, @max(scale, @max(n1.n_scale, n2.n_scale)));

    const prod = if (len1 <= VECTOR_SIZE and len2 <= VECTOR_SIZE)
        try fastMul(a, n1, len1, n2, len2)
    else
        try standardMul(a, n1, len1, n2, len2);

    prod.sign = if (n1.sign == n2.sign) .plus else .minus;
    prod.n_len -= full_scale;
    prod.n_scale = prod_scale;
    rmLeadingZeros(prod);
    if (isZero(prod)) {
        prod.sign = .plus;
        prod.n_scale = 0;
    }
    return prod;
}

// bc_multiply_vector
fn multiplyVector(n1: []const Vec, n2: []const Vec, prod: []Vec) void {
    if (n1.len == 1 and n2.len == 1) {
        prod[0] = n1[0] * n2[0];
        if (prod.len == 2) {
            prod[1] = prod[0] / BOUNDARY;
            prod[0] %= BOUNDARY;
        }
    } else {
        standardVectorMul(n1, n2, prod);
    }
}

// ---------------------------------------------------------------- div.c

// the divisor fits one word
fn fastDiv(num: []Vec, divisor: Vec, quot: []Vec) void {
    const ntop = num.len - 1;
    const qtop = quot.len - 1;
    for (0..qtop) |i| {
        if (num[ntop - i] < divisor) {
            quot[qtop - i] = 0;
            num[ntop - i - 1] += num[ntop - i] * BOUNDARY;
            continue;
        }
        quot[qtop - i] = num[ntop - i] / divisor;
        num[ntop - i] -= divisor * quot[qtop - i];
        num[ntop - i - 1] += num[ntop - i] * BOUNDARY;
        num[ntop - i] = 0;
    }
    quot[0] = num[0] / divisor;
}

// restoring division over words: the temporary quotient comes from the top
// BC_VECTOR_SIZE + 1 digits of the divisor, so it is at most one too large.
// unsigned arithmetic wraps as php's does
fn standardDiv(num: []Vec, divisor: []const Vec, divisor_len: usize, quot: []Vec) void {
    const ntop = num.len - 1;
    const dtop = divisor.len - 1;
    const qtop = quot.len - 1;
    var div_carry: Vec = 0;

    var divisor_top_digits = divisor_len % VECTOR_SIZE;
    if (divisor_top_digits == 0) divisor_top_digits = VECTOR_SIZE;
    const high_part_shift: Vec = POW_10_LUT[VECTOR_SIZE - divisor_top_digits + 1];
    const low_part_shift: Vec = POW_10_LUT[divisor_top_digits - 1];
    const divisor_high_part = divisor[dtop] *% high_part_shift +% divisor[dtop - 1] / low_part_shift;

    for (0..quot.len) |i| {
        var numerator_high_part = num[ntop - i] *% high_part_shift +% num[ntop - i - 1] / low_part_shift;
        numerator_high_part +%= div_carry *% BOUNDARY *% high_part_shift;

        if (numerator_high_part < divisor_high_part) {
            quot[qtop - i] = 0;
            div_carry = num[ntop - i];
            num[ntop - i] = 0;
            continue;
        }

        var quot_guess = numerator_high_part / divisor_high_part;
        num[ntop - i] +%= div_carry *% BOUNDARY;

        if (quot_guess == 0) {
            quot[qtop - i] = 0;
            div_carry = num[ntop - i];
            num[ntop - i] = 0;
            continue;
        }

        var borrow: Vec = 0;
        const bottom = num[num.len - divisor.len - i ..];
        var j: usize = 0;
        while (j < divisor.len - 1) : (j += 1) {
            const s = divisor[j] *% quot_guess +% borrow;
            const sub_low = s % BOUNDARY;
            borrow = s / BOUNDARY;
            if (bottom[j] >= sub_low) {
                bottom[j] -= sub_low;
            } else {
                bottom[j] +%= BOUNDARY -% sub_low;
                borrow += 1;
            }
        }
        const s = divisor[j] *% quot_guess +% borrow;
        const neg_remainder = bottom[j] < s;
        bottom[j] -%= s;

        // the guess was one too large: add the divisor back
        if (neg_remainder) {
            quot_guess -= 1;
            var carry: Vec = 0;
            j = 0;
            while (j < divisor.len - 1) : (j += 1) {
                bottom[j] +%= divisor[j] +% carry;
                carry = bottom[j] / BOUNDARY;
                bottom[j] %= BOUNDARY;
            }
            bottom[j] +%= divisor[j] +% carry;
        }

        quot[qtop - i] = quot_guess;
        div_carry = num[ntop - i];
        num[ntop - i] = 0;
    }
}

fn doDiv(a: Allocator, numerator: []const u8, numerator_size: usize, numerator_readable_size: usize, divisor: []const u8, quot: *Num, quot_size: usize) Allocator.Error!void {
    const numerator_arr = arrSizeFromLen(numerator_size);
    const divisor_arr = arrSizeFromLen(divisor.len);
    const quot_arr = numerator_arr - divisor_arr + 1;
    const quot_real_arr = @min(quot_arr, arrSizeFromLen(quot_size));

    const buf = try a.alloc(Vec, numerator_arr + divisor_arr + quot_arr);
    defer a.free(buf);
    const nv = buf[0..numerator_arr];
    const dv = buf[numerator_arr..][0..divisor_arr];
    const qv = buf[numerator_arr + divisor_arr ..][0..quot_arr];

    const extension = if (numerator_size > numerator_readable_size) numerator_size - numerator_readable_size else 0;
    const use_size = numerator_size - extension;
    convertToVectorWithZeroPad(nv, numerator[0..use_size], extension);
    convertToVector(dv, divisor);

    if (divisor_arr == 1) {
        fastDiv(nv, dv[0], qv);
    } else {
        standardDiv(nv, dv, divisor.len, qv);
    }

    convertVectorToChar(qv[0..quot_real_arr], quot.mem[0 .. quot.n_len + quot.n_scale]);
}

fn divideByOne(a: Allocator, numerator: *const Num, quot_scale_in: usize) Allocator.Error!*Num {
    const quot_scale = @min(numerator.n_scale, quot_scale_in);
    const quot = try newNumNonzeroed(a, numerator.n_len, quot_scale);
    @memcpy(quot.mem[0 .. numerator.n_len + quot_scale], numerator.raw()[0 .. numerator.n_len + quot_scale]);
    return quot;
}

fn divideByPow10(numerator: []const u8, numerator_readable_size: usize, quot: *Num, quot_size: usize, quot_scale: usize) void {
    const q = quot.mem;
    var qp: usize = 0;
    var i = quot_size;
    while (i <= quot_scale) : (i += 1) {
        q[qp] = 0;
        qp += 1;
    }
    const use_size = if (quot_size > numerator_readable_size) numerator_readable_size else quot_size;
    @memcpy(q[qp..][0..use_size], numerator[0..use_size]);
    qp += use_size;
    if (use_size < quot.n_len) {
        // 12.3 / 0.01 is 1230
        @memset(q[qp..][0 .. quot.n_len - use_size], 0);
        quot.n_scale = 0;
    } else {
        const qend = quot.n_len + quot.n_scale;
        quot.n_scale -= qend - qp;
    }
}

// bc_divide: null when dividing by zero
pub fn divide(a: Allocator, numerator: *const Num, divisor: *const Num, scale: usize) Allocator.Error!?*Num {
    if (isZero(divisor)) return null;
    const quot_scale = scale;
    if (isZero(numerator)) return try zero(a);

    if (doCompare(divisor, one(), divisor.n_scale, false) == EQUAL) {
        const quot = try divideByOne(a, numerator, quot_scale);
        quot.sign = if (isZero(quot)) .plus else if (numerator.sign == divisor.sign) .plus else .minus;
        return quot;
    }

    const nraw = numerator.raw();
    var numerator_size = std.math.add(usize, numerator.n_len, std.math.add(usize, quot_scale, divisor.n_scale) catch return error.OutOfMemory) catch return error.OutOfMemory;
    const draw = divisor.raw();
    var divisor_size = divisor.n_len + divisor.n_scale;

    var numerator_leading_zeros: usize = 0;
    while (nraw[numerator_leading_zeros] == 0) {
        numerator_leading_zeros += 1;
        if (numerator_leading_zeros == numerator_size) return try zero(a);
    }
    numerator_size -= numerator_leading_zeros;
    const nptr = nraw[numerator_leading_zeros..];

    var divisor_leading: usize = 0;
    while (draw[divisor_leading] == 0) {
        divisor_leading += 1;
        divisor_size -= 1;
    }
    const dptr = draw[divisor_leading..];

    if (divisor_size > numerator_size) return try zero(a);

    // the divisor is not 0: keep at least one digit
    var divisor_trailing_zeros: usize = 0;
    var i = divisor_size - 1;
    while (i > 0) : (i -= 1) {
        if (dptr[i] != 0) break;
        divisor_trailing_zeros += 1;
    }
    divisor_size -= divisor_trailing_zeros;
    numerator_size -= divisor_trailing_zeros;

    const quot_size = numerator_size - divisor_size + 1;
    const quot = if (quot_size > quot_scale)
        try newNumNonzeroed(a, quot_size - quot_scale, quot_scale)
    else
        try newNumNonzeroed(a, 1, quot_scale);
    errdefer freeNum(a, quot);

    const numerator_readable_size = numerator.n_len + numerator.n_scale - numerator_leading_zeros;

    if (divisor_size == 1 and dptr[0] == 1) {
        divideByPow10(nptr, numerator_readable_size, quot, quot_size, quot_scale);
        quot.sign = if (isZero(quot)) .plus else if (numerator.sign == divisor.sign) .plus else .minus;
        return quot;
    }

    try doDiv(a, nptr, numerator_size, numerator_readable_size, dptr[0..divisor_size], quot, quot_size);

    rmLeadingZeros(quot);
    if (isZero(quot)) {
        quot.sign = .plus;
        quot.n_scale = 0;
    } else {
        quot.sign = if (numerator.sign == divisor.sign) .plus else .minus;
    }
    return quot;
}

// ---------------------------------------------------------------- divmod.c

pub const DivMod = struct { quot: ?*Num, rem: *Num };

// bc_divmod: null when dividing by zero; the quotient only when asked for
pub fn divmod(a: Allocator, num1: *const Num, num2: *const Num, want_quot: bool, scale: usize) Allocator.Error!?DivMod {
    if (isZero(num2)) return null;
    const rscale = @max(num1.n_scale, std.math.add(usize, num2.n_scale, scale) catch return error.OutOfMemory);
    var temp = (try divide(a, num1, num2, 0)).?;
    defer freeNum(a, temp);
    const quotient = if (want_quot) try copyNum(a, temp) else null;
    errdefer if (quotient) |q| freeNum(a, q);
    const product = try multiply(a, temp, num2, rscale);
    freeNum(a, temp);
    temp = product;
    const rem = try sub(a, num1, temp, rscale);
    // the value of rscale changed during the calculation: this is scale
    rem.n_scale = @min(scale, rem.n_scale);
    if (isZero(rem)) {
        rem.sign = .plus;
        rem.n_scale = 0;
    }
    return .{ .quot = quotient, .rem = rem };
}

pub fn modulo(a: Allocator, num1: *const Num, num2: *const Num, scale: usize) Allocator.Error!?*Num {
    const r = (try divmod(a, num1, num2, false, scale)) orelse return null;
    return r.rem;
}

// ---------------------------------------------------------------- raise.c

pub const RaiseStatus = enum { ok, len_is_overflow, scale_is_overflow, fulllen_is_overflow, divide_by_zero };

pub const Raised = union(enum) { ok: *Num, failed: RaiseStatus };

fn multiplyVectorEx(n1: *[]Vec, n1_arr_size: usize, n2: []const Vec, n2_arr_size: usize, result: *[]Vec) usize {
    var result_arr_size = n1_arr_size + n2_arr_size;
    multiplyVector(n1.*[0..n1_arr_size], n2[0..n2_arr_size], result.*[0..result_arr_size]);
    // extra zero words only add work
    while (result.*[result_arr_size - 1] == 0) result_arr_size -= 1;
    const tmp = n1.*;
    n1.* = result.*;
    result.* = tmp;
    return result_arr_size;
}

fn fastRaise(a: Allocator, base: []const u8, exponent_in: i64, power_len: usize, power_scale: usize, power_full_len: usize) Allocator.Error!*Num {
    var exponent = exponent_in;
    var base_vector: Vec = 0;
    var bv = [1]Vec{0};
    convertToVector(&bv, base);
    base_vector = bv[0];
    while (exponent & 1 == 0) {
        base_vector *%= base_vector;
        exponent >>= 1;
    }
    var power_vector = base_vector;
    exponent >>= 1;
    while (exponent > 0) {
        base_vector *%= base_vector;
        if (exponent & 1 == 1) power_vector *%= base_vector;
        exponent >>= 1;
    }
    const power = try newNumNonzeroed(a, power_len, power_scale);
    var e = power_full_len;
    while (e > 0) {
        e -= 1;
        power.mem[e] = @intCast(power_vector % 10);
        power_vector /= 10;
    }
    return power;
}

fn standardRaise(a: Allocator, base_in: []const u8, exponent_in: i64, power_scale: usize) Allocator.Error!*Num {
    var exponent = exponent_in;
    var base = base_in;
    // the leading zeros come back in the conversion
    while (base[0] == 0) base = base[1..];

    var base_arr_size = arrSizeFromLen(base.len);
    const max_power_arr_size = std.math.mul(usize, base_arr_size, @intCast(exponent)) catch return error.OutOfMemory;
    const buf = try a.alloc(Vec, std.math.mul(usize, max_power_arr_size, 3) catch return error.OutOfMemory);
    defer a.free(buf);
    var base_vector = buf[0..max_power_arr_size];
    var power_vector = buf[max_power_arr_size..][0..max_power_arr_size];
    var tmp_result_vector = buf[2 * max_power_arr_size ..][0..max_power_arr_size];

    convertToVector(base_vector, base);

    while (exponent & 1 == 0) {
        base_arr_size = multiplyVectorEx(&base_vector, base_arr_size, base_vector, base_arr_size, &tmp_result_vector);
        exponent >>= 1;
    }

    var power_arr_size = base_arr_size;
    @memcpy(power_vector[0..base_arr_size], base_vector[0..base_arr_size]);
    exponent >>= 1;

    while (exponent > 0) {
        base_arr_size = multiplyVectorEx(&base_vector, base_arr_size, base_vector, base_arr_size, &tmp_result_vector);
        if (exponent & 1 == 1) {
            power_arr_size = multiplyVectorEx(&power_vector, power_arr_size, base_vector, base_arr_size, &tmp_result_vector);
        }
        exponent >>= 1;
    }

    var power_leading_zeros: usize = 0;
    var power_len: usize = undefined;
    var power_full_len = power_arr_size * VECTOR_SIZE;
    if (power_full_len > power_scale) {
        power_len = power_full_len - power_scale;
    } else {
        power_len = 1;
        power_leading_zeros = power_scale - power_full_len + 1;
        power_full_len = power_scale + 1;
    }
    const power = try newNumNonzeroed(a, power_len, power_scale);
    @memset(power.mem[0..power_leading_zeros], 0);
    convertVectorToChar(power_vector[0..power_arr_size], power.mem[power_leading_zeros..power_full_len]);
    return power;
}

// bc_raise: base to an integer power. a negative power divides 1 by the
// positive one at `scale`
pub fn raise(a: Allocator, base: *const Num, exponent_in: i64, scale: usize) Allocator.Error!Raised {
    var exponent = exponent_in;
    if (exponent == 0) return .{ .ok = try newOne(a) };

    var rscale: usize = undefined;
    var is_neg: bool = undefined;
    if (exponent < 0) {
        is_neg = true;
        exponent = 0 -% exponent;
        rscale = scale;
    } else {
        is_neg = false;
        rscale = @min(base.n_scale *% @as(usize, @intCast(exponent)), @max(scale, base.n_scale));
    }

    if (isZero(base)) {
        if (is_neg) return .{ .failed = .divide_by_zero };
        return .{ .ok = try zero(a) };
    }

    const uexp: usize = @intCast(exponent);
    if (base.n_len > std.math.maxInt(usize) / uexp) return .{ .failed = .len_is_overflow };
    if (base.n_scale > std.math.maxInt(usize) / uexp) return .{ .failed = .scale_is_overflow };

    const base_len = base.n_len + base.n_scale;
    const power_len = base.n_len * uexp;
    const power_scale = base.n_scale * uexp;
    if (power_len > std.math.maxInt(usize) - power_scale) return .{ .failed = .fulllen_is_overflow };
    const power_full_len = power_len + power_scale;

    const power_sign: Sign = if (base.sign == .minus and exponent & 1 == 1) .minus else .plus;

    const power = if (base_len <= VECTOR_SIZE and power_full_len <= VECTOR_SIZE * 2)
        try fastRaise(a, base.raw()[0..base_len], exponent, power_len, power_scale, power_full_len)
    else
        try standardRaise(a, base.raw()[0..base_len], exponent, power_scale);

    rmLeadingZeros(power);
    if (isZero(power)) {
        power.sign = .plus;
        power.n_scale = 0;
    } else {
        power.sign = power_sign;
    }

    if (is_neg) {
        defer freeNum(a, power);
        const result = (try divide(a, one(), power, rscale)) orelse return .{ .failed = .divide_by_zero };
        return .{ .ok = result };
    }
    power.n_scale = @min(scale, power.n_scale);
    if (isZero(power)) power.sign = .plus;
    return .{ .ok = power };
}

// ---------------------------------------------------------------- raisemod.c

pub const RaiseModStatus = enum { ok, base_has_fractional, expo_has_fractional, expo_is_negative, mod_has_fractional, mod_is_zero };

pub const RaisedMod = union(enum) { ok: *Num, failed: RaiseModStatus };

pub fn raisemod(a: Allocator, base: *Num, expo: *Num, mod: *Num, scale: usize) Allocator.Error!RaisedMod {
    if (base.n_scale != 0) return .{ .failed = .base_has_fractional };
    if (expo.n_scale != 0) return .{ .failed = .expo_has_fractional };
    if (isNeg(expo)) return .{ .failed = .expo_is_negative };
    if (mod.n_scale != 0) return .{ .failed = .mod_has_fractional };
    if (isZero(mod)) return .{ .failed = .mod_is_zero };

    // any integer mod 1 (or -1) is 0
    if (doCompare(mod, one(), mod.n_scale, false) == EQUAL) return .{ .ok = try newNum(a, 1, scale) };

    var power = try copyNum(a, base);
    defer freeNum(a, power);
    var exponent = try copyNum(a, expo);
    defer freeNum(a, exponent);
    var temp = try newOne(a);
    errdefer freeNum(a, temp);

    while (!isZero(exponent)) {
        const halved = (try divmod(a, exponent, two(), true, 0)).?;
        freeNum(a, exponent);
        exponent = halved.quot.?;
        const odd = !isZero(halved.rem);
        freeNum(a, halved.rem);
        if (odd) {
            const product = try multiply(a, temp, power, scale);
            freeNum(a, temp);
            temp = product;
            const reduced = (try modulo(a, temp, mod, scale)).?;
            freeNum(a, temp);
            temp = reduced;
        }
        const squared = try multiply(a, power, power, scale);
        freeNum(a, power);
        power = squared;
        const reduced = (try modulo(a, power, mod, scale)).?;
        freeNum(a, power);
        power = reduced;
    }
    return .{ .ok = temp };
}

// ---------------------------------------------------------------- sqrt.c

// bc_sqrt: null for a negative number
pub fn sqrt(a: Allocator, num: *Num, scale: usize) Allocator.Error!?*Num {
    if (isNeg(num)) return null;
    if (isZero(num)) return try zero(a);
    const num_cmp_one = compare(num, one(), num.n_scale);
    if (num_cmp_one == EQUAL) return try newOne(a);

    const rscale = @max(scale, num.n_scale);
    var cscale: usize = undefined;
    const point5 = try newNum(a, 1, 1);
    defer freeNum(a, point5);
    point5.mem[1] = 5;

    var guess: *Num = undefined;
    if (num_cmp_one == RIGHT_GREATER) {
        // between 0 and 1: start at 1
        guess = try newOne(a);
        cscale = num.n_scale;
    } else {
        // start at 10^(exp/2)
        const ten = try int2num(a, 10);
        defer freeNum(a, ten);
        const len_num = try int2num(a, @intCast(num.n_len));
        defer freeNum(a, len_num);
        const half = try multiply(a, len_num, point5, 0);
        defer freeNum(a, half);
        half.n_scale = 0;
        guess = switch (try raise(a, ten, num2long(half), 0)) {
            .ok => |r| r,
            .failed => return error.OutOfMemory,
        };
        cscale = 3;
    }
    errdefer freeNum(a, guess);

    var guess1 = try zero(a);
    defer freeNum(a, guess1);
    var diff = try zero(a);
    defer freeNum(a, diff);

    var done = false;
    while (!done) {
        freeNum(a, guess1);
        guess1 = try copyNum(a, guess);
        const q = (try divide(a, num, guess, cscale)).?;
        freeNum(a, guess);
        guess = q;
        const s = try add(a, guess, guess1, 0);
        freeNum(a, guess);
        guess = s;
        const m = try multiply(a, guess, point5, cscale);
        freeNum(a, guess);
        guess = m;
        const d = try sub(a, guess, guess1, cscale + 1);
        freeNum(a, diff);
        diff = d;
        if (isNearZero(diff, cscale)) {
            if (cscale < rscale + 1) {
                cscale = @min(cscale * 3, rscale + 1);
            } else {
                done = true;
            }
        }
    }

    const result = (try divide(a, guess, one(), rscale)).?;
    freeNum(a, guess);
    return result;
}

// ---------------------------------------------------------------- round.c

pub const RoundingMode = enum { half_away_from_zero, half_towards_zero, half_even, half_odd, towards_zero, away_from_zero, negative_infinity, positive_infinity };

pub const Rounded = struct { num: *Num, scale: usize };

pub fn round(a: Allocator, num: *Num, precision: i64, mode: RoundingMode) Allocator.Error!Rounded {
    // rounding to an integer position beyond the number: 0, or one unit
    // there away from zero
    if (precision < 0 and num.n_len < @as(u64, @intCast(-(precision + 1))) + 1) {
        switch (mode) {
            .half_away_from_zero, .half_towards_zero, .half_even, .half_odd, .towards_zero => return .{ .num = try zero(a), .scale = 0 },
            .positive_infinity => if (num.sign == .minus) return .{ .num = try zero(a), .scale = 0 },
            .negative_infinity => if (num.sign == .plus) return .{ .num = try zero(a), .scale = 0 },
            .away_from_zero => {},
        }
        if (isZero(num)) return .{ .num = try zero(a), .scale = 0 };
        // negated in unsigned space so the most negative precision fits
        const magnitude: u64 = 0 -% @as(u64, @bitCast(precision));
        const result = try newNum(a, std.math.add(usize, magnitude, 1) catch return error.OutOfMemory, 0);
        result.mem[0] = 1;
        result.sign = num.sign;
        return .{ .num = result, .scale = 0 };
    }

    // like bcadd('1', '1', 4) gives '2.0000', pad with zeros
    if (precision >= 0 and num.n_scale <= @as(u64, @intCast(precision))) {
        const p: usize = @intCast(precision);
        if (num.n_scale == p) return .{ .num = try copyNum(a, num), .scale = p };
        const result = try newNum(a, num.n_len, p);
        result.sign = num.sign;
        @memcpy(result.mem[0 .. num.n_len + num.n_scale], num.digits());
        return .{ .num = result, .scale = p };
    }

    // the early returns keep this from going negative
    const rounded_len: usize = @intCast(@as(i64, @intCast(num.n_len)) + precision);
    var result = if (rounded_len == 0)
        try newNum(a, 1, 0)
    else blk: {
        const r = try newNum(a, num.n_len, if (precision > 0) @as(usize, @intCast(precision)) else 0);
        @memcpy(r.mem[0..rounded_len], num.raw()[0..rounded_len]);
        break :blk r;
    };
    errdefer freeNum(a, result);
    result.sign = num.sign;

    const nd = num.raw();
    var np = rounded_len;
    const decision: enum { up, check_zero, loop } = switch (mode) {
        .half_away_from_zero => if (nd[np] >= 5) .up else .check_zero,
        .half_towards_zero, .half_even, .half_odd => if (nd[np] > 5) .up else if (nd[np] < 5) .check_zero else .loop,
        .positive_infinity => if (num.sign != .plus) .check_zero else if (nd[np] > 0) .up else .loop,
        .negative_infinity => if (num.sign != .minus) .check_zero else if (nd[np] > 0) .up else .loop,
        .towards_zero => .check_zero,
        .away_from_zero => if (nd[np] > 0) .up else .loop,
    };

    var go_up = decision == .up;
    if (decision == .loop) {
        var count = num.n_len + num.n_scale - rounded_len - 1;
        np += 1;
        while (count > 0 and nd[np] == 0) {
            count -= 1;
            np += 1;
        }
        if (count > 0) {
            go_up = true;
        } else switch (mode) {
            .half_towards_zero, .positive_infinity, .negative_infinity, .away_from_zero => {},
            .half_even => go_up = !(rounded_len == 0 or nd[rounded_len - 1] % 2 == 0),
            .half_odd => go_up = !(rounded_len != 0 and nd[rounded_len - 1] % 2 == 1),
            else => unreachable,
        }
    }

    if (go_up) {
        var tmp: *Num = undefined;
        if (rounded_len == 0) {
            tmp = try newNum(a, num.n_len + 1, 0);
            tmp.mem[0] = 1;
            tmp.sign = num.sign;
        } else {
            const scaled_one = try newNum(a, result.n_len, result.n_scale);
            defer freeNum(a, scaled_one);
            scaled_one.mem[rounded_len - 1] = 1;
            tmp = try doAdd(a, result, scaled_one);
            tmp.sign = result.sign;
        }
        freeNum(a, result);
        result = tmp;
    }

    const scale = result.n_scale;
    if (isZero(result)) {
        result.sign = .plus;
        result.n_scale = 0;
    }
    return .{ .num = result, .scale = scale };
}

// ---------------------------------------------------------------- floor_or_ceil.c

pub fn floorOrCeil(a: Allocator, num: *const Num, is_floor: bool) Allocator.Error!*Num {
    var result = try newNum(a, num.n_len, 0);
    result.sign = num.sign;
    @memcpy(result.mem[0..num.n_len], num.raw()[0..num.n_len]);

    const settled = num.n_scale == 0 or result.sign == (if (is_floor) Sign.plus else Sign.minus);
    if (!settled) {
        var any = false;
        for (num.raw()[num.n_len..][0..num.n_scale]) |c| if (c != 0) {
            any = true;
            break;
        };
        if (any) {
            const tmp = try doAdd(a, result, one());
            tmp.sign = result.sign;
            freeNum(a, result);
            result = tmp;
        }
    }
    if (isZero(result)) result.sign = .plus;
    return result;
}

test "str2num and num2str round trip" {
    const a = std.testing.allocator;
    const cases = [_][]const u8{ "0", "1", "-1", "123.456", "-0.001", "100.000" };
    for (cases) |c| {
        var fs: usize = 0;
        const n = (try str2num(a, c, 0, &fs, true)).?;
        defer freeNum(a, n);
        const s = try num2str(a, n, fs);
        defer a.free(s);
        try std.testing.expectEqualStrings(c, s);
    }
}
