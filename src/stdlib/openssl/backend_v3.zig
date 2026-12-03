// php's ext/openssl/openssl_backend_v3.c: keys from php arrays through
// OSSL_PARAM, key details, and the algorithm lookups in php's libctx
const std = @import("std");
const c = @import("c_openssl");
const openssl = @import("openssl.zig");
const backend = @import("backend_common.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };

const storeErrors = openssl.storeErrors;
const hashFind = backend.hashFind;

// php_openssl_pkey_new_from_name
pub fn pkeyNewFromName(name: [*:0]const u8, _: c_int) ?*c.EVP_PKEY_CTX {
    return c.EVP_PKEY_CTX_new_from_name(openssl.libctx(), name, openssl.propq);
}

// php_openssl_pkey_new_from_pkey
pub fn pkeyNewFromPkey(pkey: *c.EVP_PKEY) ?*c.EVP_PKEY_CTX {
    return c.EVP_PKEY_CTX_new_from_pkey(openssl.libctx(), pkey, openssl.propq);
}

// OPENSSL_PKEY_SET_BN: a big number from the array's binary string
fn setBn(data: *PhpArray, name: []const u8) ?*c.BIGNUM {
    const v = hashFind(data, name) orelse return null;
    if (v != .string) return null;
    const bytes = v.string.bytes();
    return c.BN_bin2bn(bytes.ptr, @as(c_int, @truncate(@as(i64, @intCast(bytes.len)))), null);
}

// the BIGNUMs one key's array names, freed together
fn Bns(comptime names: []const []const u8) type {
    return struct {
        v: [names.len]?*c.BIGNUM = @splat(null),

        const Self = @This();

        fn load(self: *Self, data: *PhpArray) void {
            inline for (names, 0..) |n, i| self.v[i] = setBn(data, n);
        }

        fn get(self: *const Self, comptime name: []const u8) ?*c.BIGNUM {
            inline for (names, 0..) |n, i| if (comptime std.mem.eql(u8, n, name)) return self.v[i];
            @compileError("no " ++ name);
        }

        fn set(self: *Self, comptime name: []const u8, bn: ?*c.BIGNUM) void {
            inline for (names, 0..) |n, i| if (comptime std.mem.eql(u8, n, name)) {
                self.v[i] = bn;
                return;
            };
            @compileError("no " ++ name);
        }

        fn free(self: *Self) void {
            for (self.v) |bn| c.BN_free(bn);
        }
    };
}

fn pushBn(bld: *c.OSSL_PARAM_BLD, key: [*:0]const u8, bn: ?*c.BIGNUM) c_int {
    return c.OSSL_PARAM_BLD_push_BN(bld, key, bn);
}

// php_openssl_pkey_init_rsa
pub fn pkeyInitRsa(ctx: *NativeContext, data: *PhpArray) ?*c.EVP_PKEY {
    var bn: Bns(&.{ "n", "e", "d", "p", "q", "dmp1", "dmq1", "iqmp" }) = .{};
    var pkey: ?*c.EVP_PKEY = null;
    const pctx = pkeyNewFromName("RSA", c.EVP_PKEY_RSA);
    const bld = c.OSSL_PARAM_BLD_new();
    var params: ?*c.OSSL_PARAM = null;
    bn.load(data);
    defer {
        storeErrors(ctx.vm);
        c.EVP_PKEY_CTX_free(pctx);
        c.OSSL_PARAM_free(params);
        c.OSSL_PARAM_BLD_free(bld);
        bn.free();
    }
    if (pctx == null or bld == null or bn.get("n") == null or bn.get("d") == null) return null;
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_N, bn.get("n"));
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_D, bn.get("d"));
    if (bn.get("e")) |e| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_E, e);
    if (bn.get("p")) |p| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_FACTOR1, p);
    if (bn.get("q")) |q| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_FACTOR2, q);
    if (bn.get("dmp1")) |x| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_EXPONENT1, x);
    if (bn.get("dmq1")) |x| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_EXPONENT2, x);
    if (bn.get("iqmp")) |x| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_RSA_COEFFICIENT1, x);
    params = c.OSSL_PARAM_BLD_to_param(bld);
    if (params == null) return null;
    if (c.EVP_PKEY_fromdata_init(pctx) <= 0 or c.EVP_PKEY_fromdata(pctx, &pkey, c.EVP_PKEY_KEYPAIR, params) <= 0) return null;
    return pkey;
}

// the key the parameters describe, or a new key over them when they hold
// no key: php_openssl_pkey_init_dsa's and _dh's ending
fn keyOrGenerate(param_key: *c.EVP_PKEY, pctx: *?*c.EVP_PKEY_CTX, has_key: bool) ?*c.EVP_PKEY {
    if (has_key) {
        _ = c.EVP_PKEY_up_ref(param_key);
        return param_key;
    }
    c.EVP_PKEY_CTX_free(pctx.*);
    pctx.* = pkeyNewFromPkey(param_key);
    var pkey: ?*c.EVP_PKEY = null;
    if (c.EVP_PKEY_keygen_init(pctx.*) <= 0 or c.EVP_PKEY_keygen(pctx.*, &pkey) <= 0) return null;
    return pkey;
}

// php_openssl_pkey_init_dsa
pub fn pkeyInitDsa(ctx: *NativeContext, data: *PhpArray, is_private: *bool) ?*c.EVP_PKEY {
    var bn: Bns(&.{ "p", "q", "g", "priv_key", "pub_key" }) = .{};
    var param_key: ?*c.EVP_PKEY = null;
    var pctx = pkeyNewFromName("DSA", c.EVP_PKEY_DSA);
    const bld = c.OSSL_PARAM_BLD_new();
    var params: ?*c.OSSL_PARAM = null;
    bn.load(data);
    is_private.* = false;
    defer {
        storeErrors(ctx.vm);
        c.EVP_PKEY_free(param_key);
        c.EVP_PKEY_CTX_free(pctx);
        c.OSSL_PARAM_free(params);
        c.OSSL_PARAM_BLD_free(bld);
        bn.free();
    }
    if (pctx == null or bld == null or bn.get("p") == null or bn.get("q") == null or bn.get("g") == null) return null;
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_FFC_P, bn.get("p"));
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_FFC_Q, bn.get("q"));
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_FFC_G, bn.get("g"));
    // php ignores priv_key without pub_key here, unlike for dh
    if (bn.get("pub_key")) |pub_key| {
        _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_PUB_KEY, pub_key);
        if (bn.get("priv_key")) |priv| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_PRIV_KEY, priv);
    }
    params = c.OSSL_PARAM_BLD_to_param(bld);
    if (params == null) return null;
    if (c.EVP_PKEY_fromdata_init(pctx) <= 0 or c.EVP_PKEY_fromdata(pctx, &param_key, c.EVP_PKEY_KEYPAIR, params) <= 0) return null;
    const has_key = bn.get("pub_key") != null;
    is_private.* = if (has_key) bn.get("priv_key") != null else true;
    return keyOrGenerate(param_key.?, &pctx, has_key);
}

// php_openssl_pkey_init_dh
pub fn pkeyInitDh(ctx: *NativeContext, data: *PhpArray, is_private: *bool) ?*c.EVP_PKEY {
    var bn: Bns(&.{ "p", "q", "g", "priv_key", "pub_key" }) = .{};
    var param_key: ?*c.EVP_PKEY = null;
    var pctx = pkeyNewFromName("DH", c.EVP_PKEY_DH);
    const bld = c.OSSL_PARAM_BLD_new();
    var params: ?*c.OSSL_PARAM = null;
    bn.load(data);
    is_private.* = false;
    defer {
        storeErrors(ctx.vm);
        c.EVP_PKEY_free(param_key);
        c.EVP_PKEY_CTX_free(pctx);
        c.OSSL_PARAM_free(params);
        c.OSSL_PARAM_BLD_free(bld);
        bn.free();
    }
    if (pctx == null or bld == null or bn.get("p") == null or bn.get("g") == null) return null;
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_FFC_P, bn.get("p"));
    _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_FFC_G, bn.get("g"));
    if (bn.get("q")) |q| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_FFC_Q, q);
    if (bn.get("priv_key")) |priv| {
        _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_PRIV_KEY, priv);
        if (bn.get("pub_key") == null) {
            bn.set("pub_key", backend.dhPubFromPriv(ctx, priv, bn.get("g").?, bn.get("p").?) orelse return null);
        }
    }
    if (bn.get("pub_key")) |pub_key| _ = pushBn(bld.?, c.OSSL_PKEY_PARAM_PUB_KEY, pub_key);
    params = c.OSSL_PARAM_BLD_to_param(bld);
    if (params == null) return null;
    if (c.EVP_PKEY_fromdata_init(pctx) <= 0 or c.EVP_PKEY_fromdata(pctx, &param_key, c.EVP_PKEY_KEYPAIR, params) <= 0) return null;
    const has_key = bn.get("pub_key") != null or bn.get("priv_key") != null;
    is_private.* = if (has_key) bn.get("priv_key") != null else true;
    return keyOrGenerate(param_key.?, &pctx, has_key);
}

// php_openssl_pkey_init_ec
pub fn pkeyInitEc(ctx: *NativeContext, data: *PhpArray, is_private: *bool) RuntimeError!?*c.EVP_PKEY {
    var nid: c_int = c.NID_undef;
    var bn: Bns(&.{ "p", "a", "b", "order", "g_x", "g_y", "cofactor", "x", "y", "d" }) = .{};
    var point_g: ?*c.EC_POINT = null;
    var point_q: ?*c.EC_POINT = null;
    var point_g_buf: [*c]u8 = null;
    var point_q_buf: [*c]u8 = null;
    var group: ?*c.EC_GROUP = null;
    var param_key: ?*c.EVP_PKEY = null;
    var pkey: ?*c.EVP_PKEY = null;
    var pctx = pkeyNewFromName("EC", c.EVP_PKEY_EC);
    const bctx = c.BN_CTX_new();
    var params: ?*c.OSSL_PARAM = null;
    const bld = c.OSSL_PARAM_BLD_new();
    is_private.* = false;
    defer {
        storeErrors(ctx.vm);
        c.EVP_PKEY_free(param_key);
        c.EVP_PKEY_CTX_free(pctx);
        c.BN_CTX_free(bctx);
        c.OSSL_PARAM_free(params);
        c.OSSL_PARAM_BLD_free(bld);
        c.EC_GROUP_free(group);
        c.EC_POINT_free(point_g);
        c.EC_POINT_free(point_q);
        c.CRYPTO_free(point_g_buf, "", 0);
        c.CRYPTO_free(point_q_buf, "", 0);
        bn.free();
    }
    if (pctx == null or bld == null or bctx == null) return null;
    const b = bld.?;

    const curve_name_zv = hashFind(data, "curve_name");
    if (curve_name_zv != null and curve_name_zv.? == .string and curve_name_zv.?.string.bytes().len > 0) {
        const name = try ctx.vm.transientZ(curve_name_zv.?.string.bytes());
        nid = c.OBJ_sn2nid(name.ptr);
        if (nid == c.NID_undef) {
            try openssl.warn(ctx, "Unknown elliptic curve (short) name {s}", .{std.mem.sliceTo(name, 0)});
            return null;
        }
        group = c.EC_GROUP_new_by_curve_name_ex(openssl.libctx(), openssl.propq, nid);
        if (group == null) return null;
        const bytes = curve_name_zv.?.string.bytes();
        if (c.OSSL_PARAM_BLD_push_utf8_string(b, c.OSSL_PKEY_PARAM_GROUP_NAME, bytes.ptr, bytes.len) == 0) return null;
    } else {
        bn.set("p", setBn(data, "p"));
        bn.set("a", setBn(data, "a"));
        bn.set("b", setBn(data, "b"));
        bn.set("order", setBn(data, "order"));
        const p = bn.get("p");
        const a = bn.get("a");
        const bb = bn.get("b");
        const order = bn.get("order");
        if (p == null or a == null or bb == null or order == null) {
            if (p == null and a == null and bb == null and order == null) {
                try openssl.warn(ctx, "Missing params: curve_name", .{});
            } else {
                try openssl.warn(ctx, "Missing params: curve_name or p, a, b, order", .{});
            }
            return null;
        }
        if (pushBn(b, c.OSSL_PKEY_PARAM_EC_P, p) == 0 or
            pushBn(b, c.OSSL_PKEY_PARAM_EC_A, a) == 0 or
            pushBn(b, c.OSSL_PKEY_PARAM_EC_B, bb) == 0 or
            pushBn(b, c.OSSL_PKEY_PARAM_EC_ORDER, order) == 0 or
            c.OSSL_PARAM_BLD_push_utf8_string(b, c.OSSL_PKEY_PARAM_EC_FIELD_TYPE, c.SN_X9_62_prime_field, 0) == 0) return null;
        group = c.EC_GROUP_new_curve_GFp(p, a, bb, bctx);
        if (group == null) return null;
        point_g = c.EC_POINT_new(group);
        if (point_g == null) return null;

        const generator_zv = hashFind(data, "generator");
        if (generator_zv != null and generator_zv.? == .string and generator_zv.?.string.bytes().len > 0) {
            const gen = generator_zv.?.string.bytes();
            if (c.EC_POINT_oct2point(group, point_g, gen.ptr, gen.len, bctx) == 0 or
                c.OSSL_PARAM_BLD_push_octet_string(b, c.OSSL_PKEY_PARAM_EC_GENERATOR, gen.ptr, gen.len) == 0) return null;
        } else {
            bn.set("g_x", setBn(data, "g_x"));
            bn.set("g_y", setBn(data, "g_y"));
            if (bn.get("g_x") == null or bn.get("g_y") == null) {
                try openssl.warn(ctx, "Missing params: generator or g_x and g_y", .{});
                return null;
            }
            if (c.EC_POINT_set_affine_coordinates(group, point_g, bn.get("g_x"), bn.get("g_y"), bctx) == 0) return null;
            const len = c.EC_POINT_point2buf(group, point_g, c.POINT_CONVERSION_COMPRESSED, &point_g_buf, bctx);
            if (len == 0) return null;
            if (c.OSSL_PARAM_BLD_push_octet_string(b, c.OSSL_PKEY_PARAM_EC_GENERATOR, point_g_buf, len) == 0) return null;
        }

        const seed_zv = hashFind(data, "seed");
        if (seed_zv != null and seed_zv.? == .string and seed_zv.?.string.bytes().len > 0) {
            const seed = seed_zv.?.string.bytes();
            if (c.EC_GROUP_set_seed(group, seed.ptr, seed.len) == 0 or
                c.OSSL_PARAM_BLD_push_octet_string(b, c.OSSL_PKEY_PARAM_EC_SEED, seed.ptr, seed.len) == 0) return null;
        }

        bn.set("cofactor", setBn(data, "cofactor"));
        const cofactor = bn.get("cofactor");
        if ((cofactor != null and pushBn(b, c.OSSL_PKEY_PARAM_EC_COFACTOR, cofactor) == 0) or
            c.EC_GROUP_set_generator(group, point_g, order, cofactor) == 0) return null;
        nid = c.EC_GROUP_check_named_curve(group, 0, bctx);
    }

    // custom params not supported with sm2
    if (nid != c.NID_sm2) {
        bn.set("d", setBn(data, "d"));
        bn.set("x", setBn(data, "x"));
        bn.set("y", setBn(data, "y"));
        if (bn.get("d")) |d| {
            point_q = c.EC_POINT_new(group);
            if (point_q == null or c.EC_POINT_mul(group, point_q, d, null, null, bctx) == 0 or
                pushBn(b, c.OSSL_PKEY_PARAM_PRIV_KEY, d) == 0) return null;
        } else if (bn.get("x") != null and bn.get("y") != null) {
            // openssl takes no EC_PUB_X/EC_PUB_Y: the encoded point instead
            point_q = c.EC_POINT_new(group);
            if (point_q == null or c.EC_POINT_set_affine_coordinates(group, point_q, bn.get("x"), bn.get("y"), bctx) == 0) return null;
        }
        if (point_q != null) {
            const len = c.EC_POINT_point2buf(group, point_q, c.POINT_CONVERSION_COMPRESSED, &point_q_buf, bctx);
            if (len == 0 or c.OSSL_PARAM_BLD_push_octet_string(b, c.OSSL_PKEY_PARAM_PUB_KEY, point_q_buf, len) == 0) return null;
        }
    }

    params = c.OSSL_PARAM_BLD_to_param(b);
    if (params == null) return null;
    const has_d = bn.get("d") != null;
    if (has_d or (bn.get("x") != null and bn.get("y") != null)) {
        if (c.EVP_PKEY_fromdata_init(pctx) <= 0 or c.EVP_PKEY_fromdata(pctx, &param_key, c.EVP_PKEY_KEYPAIR, params) <= 0) return null;
        c.EVP_PKEY_CTX_free(pctx);
        pctx = c.EVP_PKEY_CTX_new(param_key, null);
        if (pctx == null) return null;
    }
    if (c.EVP_PKEY_check(pctx) != 0 or c.EVP_PKEY_public_check_quick(pctx) != 0) {
        is_private.* = has_d;
        _ = c.EVP_PKEY_up_ref(param_key);
        pkey = param_key;
    } else {
        is_private.* = true;
        if (c.EVP_PKEY_keygen_init(pctx) != 1 or
            c.EVP_PKEY_CTX_set_params(pctx, params) != 1 or
            c.EVP_PKEY_generate(pctx, &pkey) != 1) return null;
    }
    return pkey;
}

// php_openssl_pkey_object_curve_25519_448
pub fn pkeyObjectCurve25519448(ctx: *NativeContext, name: []const u8, data: *PhpArray) RuntimeError!NativeResult {
    var pkey: ?*c.EVP_PKEY = null;
    var pctx: ?*c.EVP_PKEY_CTX = null;
    var params: ?*c.OSSL_PARAM = null;
    const bld = c.OSSL_PARAM_BLD_new();
    defer {
        storeErrors(ctx.vm);
        c.EVP_PKEY_CTX_free(pctx);
        c.OSSL_PARAM_free(params);
        c.OSSL_PARAM_BLD_free(bld);
    }
    const fail = NativeResult.scalar(.{ .bool = false });
    const b = bld orelse return fail;
    const priv_key = hashFind(data, "priv_key");
    if (priv_key) |v| if (v == .string and v.string.bytes().len > 0) {
        const bytes = v.string.bytes();
        if (c.OSSL_PARAM_BLD_push_octet_string(b, c.OSSL_PKEY_PARAM_PRIV_KEY, bytes.ptr, bytes.len) == 0) return fail;
    };
    const pub_key = hashFind(data, "pub_key");
    if (pub_key) |v| if (v == .string and v.string.bytes().len > 0) {
        const bytes = v.string.bytes();
        if (c.OSSL_PARAM_BLD_push_octet_string(b, c.OSSL_PKEY_PARAM_PUB_KEY, bytes.ptr, bytes.len) == 0) return fail;
    };
    params = c.OSSL_PARAM_BLD_to_param(b);
    pctx = pkeyNewFromName((try ctx.vm.transientZ(name)).ptr, 0);
    if (params == null or pctx == null) return fail;
    var is_private: bool = undefined;
    // the elements' presence decides, whatever they hold, as php's check does
    if (pub_key != null or priv_key != null) {
        if (c.EVP_PKEY_fromdata_init(pctx) <= 0 or c.EVP_PKEY_fromdata(pctx, &pkey, c.EVP_PKEY_KEYPAIR, params) <= 0) return fail;
        is_private = priv_key != null;
    } else {
        is_private = true;
        if (c.EVP_PKEY_keygen_init(pctx) <= 0 or c.EVP_PKEY_keygen(pctx, &pkey) <= 0) return fail;
    }
    const k = pkey orelse return fail;
    return openssl.pkeyResult(ctx, k, is_private);
}

// php_openssl_copy_bn_param
fn copyBnParam(ctx: *NativeContext, ary: *PhpArray, pkey: *c.EVP_PKEY, param: [*:0]const u8, name: []const u8) RuntimeError!void {
    var bn: ?*c.BIGNUM = null;
    if (c.EVP_PKEY_get_bn_param(pkey, param, &bn) > 0) {
        defer c.BN_free(bn);
        try backend.addBnToArray(ctx, ary, bn, name);
    }
}

// php_openssl_copy_octet_string_param
fn copyOctetStringParam(ctx: *NativeContext, ary: *PhpArray, pkey: *c.EVP_PKEY, param: [*:0]const u8, name: []const u8) RuntimeError!void {
    var buf: [64]u8 = undefined;
    var len: usize = 0;
    if (c.EVP_PKEY_get_octet_string_param(pkey, param, &buf, buf.len, &len) > 0) {
        try ary.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed(name) }, buf[0..len]);
    }
}

fn subArray(ctx: *NativeContext, return_value: *PhpArray, name: []const u8) RuntimeError!*PhpArray {
    const ary = try ctx.createArray();
    try return_value.set(ctx.allocator, .{ .string = Value.String.borrowed(name) }, .{ .array = ary });
    return ary;
}

// php_openssl_copy_curve_25519_448_params
fn copyCurve25519448Params(ctx: *NativeContext, return_value: *PhpArray, assoc_name: []const u8, pkey: *c.EVP_PKEY) RuntimeError!void {
    const ary = try subArray(ctx, return_value, assoc_name);
    try copyOctetStringParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PRIV_KEY, "priv_key");
    try copyOctetStringParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PUB_KEY, "pub_key");
}

// php_openssl_pkey_get_details: the key's parameters under its type's
// name; the type's OPENSSL_KEYTYPE_* or -1
pub fn pkeyGetDetails(ctx: *NativeContext, return_value: *PhpArray, pkey: *c.EVP_PKEY) RuntimeError!i64 {
    var base_id: c_int = 0;
    if (c.EVP_PKEY_get_id(pkey) != c.EVP_PKEY_KEYMGMT) {
        base_id = c.EVP_PKEY_get_base_id(pkey);
    } else if (c.EVP_PKEY_get0_type_name(pkey)) |type_name| {
        const nid = c.OBJ_txt2nid(type_name);
        if (nid != c.NID_undef) base_id = c.EVP_PKEY_type(nid);
    }
    switch (base_id) {
        c.EVP_PKEY_RSA => {
            const ary = try subArray(ctx, return_value, "rsa");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_N, "n");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_E, "e");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_D, "d");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_FACTOR1, "p");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_FACTOR2, "q");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_EXPONENT1, "dmp1");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_EXPONENT2, "dmq1");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_RSA_COEFFICIENT1, "iqmp");
            return backend.OPENSSL_KEYTYPE_RSA;
        },
        c.EVP_PKEY_DSA => {
            const ary = try subArray(ctx, return_value, "dsa");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_FFC_P, "p");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_FFC_Q, "q");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_FFC_G, "g");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PRIV_KEY, "priv_key");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PUB_KEY, "pub_key");
            return backend.OPENSSL_KEYTYPE_DSA;
        },
        c.EVP_PKEY_DH => {
            const ary = try subArray(ctx, return_value, "dh");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_FFC_P, "p");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_FFC_G, "g");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PRIV_KEY, "priv_key");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PUB_KEY, "pub_key");
            return backend.OPENSSL_KEYTYPE_DH;
        },
        c.EVP_PKEY_EC => {
            const ary = try subArray(ctx, return_value, "ec");
            var buf: [64]u8 = undefined;
            var len: usize = 0;
            if (c.EVP_PKEY_get_utf8_string_param(pkey, c.OSSL_PKEY_PARAM_GROUP_NAME, &buf, buf.len, &len) > 0) {
                const curve_name = buf[0..len];
                try ary.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("curve_name") }, curve_name);
                const name_z = try ctx.vm.transientZ(curve_name);
                const nid = c.OBJ_sn2nid(name_z.ptr);
                if (nid != c.NID_undef) {
                    if (c.OBJ_nid2obj(nid)) |obj| {
                        // openssl recommends 80 bytes
                        var oid_buf: [80]u8 = undefined;
                        const oid_len = c.OBJ_obj2txt(&oid_buf, oid_buf.len, obj, 1);
                        const n: usize = @intCast(@max(0, @min(oid_len, oid_buf.len - 1)));
                        try ary.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("curve_oid") }, oid_buf[0..n]);
                        c.ASN1_OBJECT_free(obj);
                    }
                }
            }
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_EC_PUB_X, "x");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_EC_PUB_Y, "y");
            try copyBnParam(ctx, ary, pkey, c.OSSL_PKEY_PARAM_PRIV_KEY, "d");
            return backend.OPENSSL_KEYTYPE_EC;
        },
        c.EVP_PKEY_X25519 => {
            try copyCurve25519448Params(ctx, return_value, "x25519", pkey);
            return backend.OPENSSL_KEYTYPE_X25519;
        },
        c.EVP_PKEY_ED25519 => {
            try copyCurve25519448Params(ctx, return_value, "ed25519", pkey);
            return backend.OPENSSL_KEYTYPE_ED25519;
        },
        c.EVP_PKEY_X448 => {
            try copyCurve25519448Params(ctx, return_value, "x448", pkey);
            return backend.OPENSSL_KEYTYPE_X448;
        },
        c.EVP_PKEY_ED448 => {
            try copyCurve25519448Params(ctx, return_value, "ed448", pkey);
            return backend.OPENSSL_KEYTYPE_ED448;
        },
        else => return -1,
    }
}

// php_openssl_dh_compute_key
pub fn dhComputeKey(ctx: *NativeContext, pkey: *c.EVP_PKEY, pub_str: []const u8) RuntimeError!?Value.String {
    const peer_key = c.EVP_PKEY_new();
    defer c.EVP_PKEY_free(peer_key);
    if (peer_key == null or c.EVP_PKEY_copy_parameters(peer_key, pkey) <= 0 or
        c.EVP_PKEY_set1_encoded_public_key(peer_key, pub_str.ptr, pub_str.len) <= 0)
    {
        storeErrors(ctx.vm);
        return null;
    }
    return backend.pkeyDerive(ctx, pkey, peer_key.?, 0);
}

// php_openssl_get_evp_md_by_name: a legacy name first, then a fetch
pub fn getEvpMdByName(name: [*:0]const u8) ?*const c.EVP_MD {
    const lc = openssl.libctx();
    if (c.OBJ_NAME_get(name, c.OBJ_NAME_TYPE_MD_METH)) |dp| return @ptrCast(dp);
    return c.EVP_MD_fetch(lc, name, openssl.propq);
}

// php_openssl_digest_names
fn digestName(algo: i64) ?[*:0]const u8 {
    return switch (algo) {
        backend.OPENSSL_ALGO_SHA1 => "SHA1",
        backend.OPENSSL_ALGO_MD5 => "MD5",
        backend.OPENSSL_ALGO_MD4 => "MD4",
        backend.OPENSSL_ALGO_SHA224 => "SHA224",
        backend.OPENSSL_ALGO_SHA256 => "SHA256",
        backend.OPENSSL_ALGO_SHA384 => "SHA384",
        backend.OPENSSL_ALGO_SHA512 => "SHA512",
        backend.OPENSSL_ALGO_RMD160 => "RIPEMD160",
        else => null,
    };
}

// php_openssl_get_evp_md_from_algo
pub fn getEvpMdFromAlgo(algo: i64) ?*const c.EVP_MD {
    return getEvpMdByName(digestName(algo) orelse return null);
}

// php_openssl_release_evp_md: EVP_MD_free leaves a legacy method alone
pub fn releaseEvpMd(md: ?*const c.EVP_MD) void {
    if (md) |m| c.EVP_MD_free(@constCast(m));
}

// php_openssl_cipher_names
fn cipherName(algo: i64) ?[*:0]const u8 {
    return switch (algo) {
        backend.PHP_OPENSSL_CIPHER_RC2_40 => "RC2-40-CBC",
        backend.PHP_OPENSSL_CIPHER_RC2_128 => "RC2-CBC",
        backend.PHP_OPENSSL_CIPHER_RC2_64 => "RC2-64-CBC",
        backend.PHP_OPENSSL_CIPHER_DES => "DES-CBC",
        backend.PHP_OPENSSL_CIPHER_3DES => "DES-EDE3-CBC",
        backend.PHP_OPENSSL_CIPHER_AES_128_CBC => "AES-128-CBC",
        backend.PHP_OPENSSL_CIPHER_AES_192_CBC => "AES-192-CBC",
        backend.PHP_OPENSSL_CIPHER_AES_256_CBC => "AES-256-CBC",
        else => null,
    };
}

// php_openssl_get_evp_cipher_by_name
pub fn getEvpCipherByName(name: [*:0]const u8) ?*const c.EVP_CIPHER {
    const lc = openssl.libctx();
    if (c.OBJ_NAME_get(name, c.OBJ_NAME_TYPE_CIPHER_METH)) |cp| return @ptrCast(cp);
    return c.EVP_CIPHER_fetch(lc, name, openssl.propq);
}

// php_openssl_get_evp_cipher_from_algo
pub fn getEvpCipherFromAlgo(algo: i64) ?*const c.EVP_CIPHER {
    return getEvpCipherByName(cipherName(algo) orelse return null);
}

// php_openssl_release_evp_cipher
pub fn releaseEvpCipher(cipher: ?*const c.EVP_CIPHER) void {
    if (cipher) |ci| c.EVP_CIPHER_free(@constCast(ci));
}

const CipherList = struct { ctx: *NativeContext, names: std.ArrayListUnmanaged([]u8) = .empty, failed: bool = false };

// php_openssl_add_cipher_name: lowercased
fn addCipherName(name: [*c]const u8, arg: ?*anyopaque) callconv(.c) void {
    const list: *CipherList = @ptrCast(@alignCast(arg.?));
    const n = std.mem.span(name);
    const lower = list.ctx.allocator.alloc(u8, n.len) catch {
        list.failed = true;
        return;
    };
    _ = std.ascii.lowerString(lower, n);
    list.names.append(list.ctx.allocator, lower) catch {
        list.ctx.allocator.free(lower);
        list.failed = true;
    };
}

// php_openssl_add_cipher_or_alias
fn addCipherOrAlias(cipher: ?*c.EVP_CIPHER, arg: ?*anyopaque) callconv(.c) void {
    _ = c.EVP_CIPHER_names_do_all(cipher, addCipherName, arg);
}

// php_openssl_add_cipher
fn addCipher(cipher: ?*c.EVP_CIPHER, arg: ?*anyopaque) callconv(.c) void {
    addCipherName(c.EVP_CIPHER_get0_name(cipher), arg);
}

fn lessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

// php_openssl_get_cipher_methods: every provided cipher's name (and its
// aliases), lowercased and sorted as php's string comparison sorts
pub fn getCipherMethods(ctx: *NativeContext, aliases: bool) RuntimeError!*PhpArray {
    var list = CipherList{ .ctx = ctx };
    defer {
        for (list.names.items) |n| ctx.allocator.free(n);
        list.names.deinit(ctx.allocator);
    }
    c.EVP_CIPHER_do_all_provided(openssl.libctx(), if (aliases) addCipherOrAlias else addCipher, &list);
    if (list.failed) return error.OutOfMemory;
    // zend_hash_sort's stable sort over string_compare_function
    std.mem.sort([]u8, list.names.items, {}, lessThan);
    const arr = try ctx.createArray();
    for (list.names.items) |n| try arr.appendCopiedString(ctx.allocator, n);
    return arr;
}

// php_openssl_pem_read_asn1_bio_x509
pub fn pemReadAsn1BioX509(in: *c.BIO) ?*c.X509 {
    var x: ?*c.X509 = c.X509_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.PEM_ASN1_read_bio(@ptrCast(&c.d2i_X509), c.PEM_STRING_X509, in, @ptrCast(&x), null, null) == null) {
        c.X509_free(x);
        return null;
    }
    return x;
}

// php_openssl_pem_read_bio_x509
pub fn pemReadBioX509(in: *c.BIO) ?*c.X509 {
    var x: ?*c.X509 = c.X509_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.PEM_read_bio_X509(in, &x, null, null) == null) {
        c.X509_free(x);
        return null;
    }
    return x;
}

// php_openssl_pem_read_bio_public_key
pub fn pemReadBioPublicKey(in: *c.BIO) ?*c.EVP_PKEY {
    return c.PEM_read_bio_PUBKEY_ex(in, null, null, null, openssl.libctx(), openssl.propq);
}

// php_openssl_pem_read_bio_private_key
pub fn pemReadBioPrivateKey(in: *c.BIO, cb: ?*const fn ([*c]u8, c_int, c_int, ?*anyopaque) callconv(.c) c_int, u: ?*anyopaque) ?*c.EVP_PKEY {
    return c.PEM_read_bio_PrivateKey_ex(in, null, cb, u, openssl.libctx(), openssl.propq);
}

// php_openssl_pem_read_bio_x509_req
pub fn pemReadBioX509Req(in: *c.BIO) ?*c.X509_REQ {
    var xr: ?*c.X509_REQ = c.X509_REQ_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.PEM_read_bio_X509_REQ(in, &xr, null, null) == null) {
        c.X509_REQ_free(xr);
        return null;
    }
    return xr;
}

// php_openssl_pem_read_bio_x509_info
pub fn pemReadBioX509Info(in: *c.BIO) ?*c.struct_stack_st_X509_INFO {
    return c.PEM_X509_INFO_read_bio_ex(in, null, null, null, openssl.libctx(), openssl.propq);
}

// php_openssl_pem_read_bio_pkcs7
pub fn pemReadBioPkcs7(in: *c.BIO) ?*c.PKCS7 {
    var p: ?*c.PKCS7 = c.PKCS7_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.PEM_read_bio_PKCS7(in, @ptrCast(&p), null, null) == null) {
        c.PKCS7_free(p);
        return null;
    }
    return p;
}

// php_openssl_pem_read_bio_cms
pub fn pemReadBioCms(in: *c.BIO) ?*c.CMS_ContentInfo {
    var ci: ?*c.CMS_ContentInfo = c.CMS_ContentInfo_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.PEM_read_bio_CMS(in, &ci, null, null) == null) {
        c.CMS_ContentInfo_free(ci);
        return null;
    }
    return ci;
}

// php_openssl_d2i_bio_cms
pub fn d2iBioCms(in: *c.BIO) ?*c.CMS_ContentInfo {
    var ci: ?*c.CMS_ContentInfo = c.CMS_ContentInfo_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.d2i_CMS_bio(in, &ci) == null) {
        c.CMS_ContentInfo_free(ci);
        return null;
    }
    return ci;
}

// php_openssl_smime_read_cms
pub fn smimeReadCms(bio: *c.BIO, bcont: *?*c.BIO) ?*c.CMS_ContentInfo {
    var ci: ?*c.CMS_ContentInfo = c.CMS_ContentInfo_new_ex(openssl.libctx(), openssl.propq) orelse return null;
    if (c.SMIME_read_CMS_ex(bio, 0, bcont, &ci) == null) {
        c.CMS_ContentInfo_free(ci);
        return null;
    }
    return ci;
}
