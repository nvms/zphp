// php's ext/openssl/openssl_backend_common.c (and php_openssl_backend.h):
// config parsing, keys from php values, key generation and derivation,
// and the symmetric cipher core of openssl_encrypt/decrypt
const std = @import("std");
const c = @import("c_openssl");
const openssl = @import("openssl.zig");
const v3 = @import("backend_v3.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const array_diff = @import("../array_diff.zig");
const strings = @import("../strings.zig");
const platform = @import("../../platform.zig");
const RuntimeError = error{ RuntimeError, OutOfMemory };

const storeErrors = openssl.storeErrors;
const warn = openssl.warn;

// ---------------------------------------------------------------- php_openssl_backend.h

pub const OPENSSL_KEYTYPE_RSA: i64 = 0;
pub const OPENSSL_KEYTYPE_DSA: i64 = 1;
pub const OPENSSL_KEYTYPE_DH: i64 = 2;
pub const OPENSSL_KEYTYPE_EC: i64 = 3;
pub const OPENSSL_KEYTYPE_X25519: i64 = 4;
pub const OPENSSL_KEYTYPE_ED25519: i64 = 5;
pub const OPENSSL_KEYTYPE_X448: i64 = 6;
pub const OPENSSL_KEYTYPE_ED448: i64 = 7;
pub const OPENSSL_KEYTYPE_DEFAULT = OPENSSL_KEYTYPE_RSA;

pub const PHP_OPENSSL_CIPHER_RC2_40: i64 = 0;
pub const PHP_OPENSSL_CIPHER_RC2_128: i64 = 1;
pub const PHP_OPENSSL_CIPHER_RC2_64: i64 = 2;
pub const PHP_OPENSSL_CIPHER_DES: i64 = 3;
pub const PHP_OPENSSL_CIPHER_3DES: i64 = 4;
pub const PHP_OPENSSL_CIPHER_AES_128_CBC: i64 = 5;
pub const PHP_OPENSSL_CIPHER_AES_192_CBC: i64 = 6;
pub const PHP_OPENSSL_CIPHER_AES_256_CBC: i64 = 7;

pub const ENCODING_DER: i64 = 0;
pub const ENCODING_SMIME: i64 = 1;
pub const ENCODING_PEM: i64 = 2;

pub const MIN_KEY_LENGTH: c_int = 384;

pub const OPENSSL_ALGO_SHA1: i64 = 1;
pub const OPENSSL_ALGO_MD5: i64 = 2;
pub const OPENSSL_ALGO_MD4: i64 = 3;
pub const OPENSSL_ALGO_SHA224: i64 = 6;
pub const OPENSSL_ALGO_SHA256: i64 = 7;
pub const OPENSSL_ALGO_SHA384: i64 = 8;
pub const OPENSSL_ALGO_SHA512: i64 = 9;
pub const OPENSSL_ALGO_RMD160: i64 = 10;

// struct php_x509_request: what an options array and the config file say
// about a key or certificate to make. the strings point into the configs
// or the options array, which outlive it
pub const X509Request = struct {
    global_config: ?*c.CONF = null,
    req_config: ?*c.CONF = null,
    md_alg: ?*const c.EVP_MD = null,
    digest: ?*const c.EVP_MD = null,
    section_name: ?[*:0]const u8 = null,
    config_filename: ?[*:0]const u8 = null,
    digest_name: ?[*:0]const u8 = null,
    extensions_section: ?[*:0]const u8 = null,
    request_extensions_section: ?[*:0]const u8 = null,
    priv_key_bits: c_int = 0,
    priv_key_type: c_int = 0,
    priv_key_encrypt: bool = false,
    curve_name: c_int = c.NID_undef,
    priv_key: ?*c.EVP_PKEY = null,
    priv_key_encrypt_cipher: ?*const c.EVP_CIPHER = null,
};

// ---------------------------------------------------------------- php values

// zend_hash_str_find: the element as stored, a php reference reading as
// neither string nor array, as php's Z_TYPE checks see it
pub fn hashFind(arr: *PhpArray, key: []const u8) ?Value {
    const e = arr.getPtr(.{ .string = Value.String.borrowed(key) }) orelse return null;
    if (e.ref != null) return .undef;
    return e.value;
}

fn hashIndexFind(arr: *PhpArray, index: i64) ?Value {
    const e = arr.getPtr(.{ .int = index }) orelse return null;
    if (e.ref) |cell| return cell.*;
    return e.value;
}

// zval_try_get_string: the bytes, transient, or null when the conversion
// threw
pub fn tryGetString(ctx: *NativeContext, v: Value) RuntimeError!?[]const u8 {
    if (v == .string) return v.string.bytes();
    var buf: [128]u8 = undefined;
    const t = array_diff.tmpString(ctx, v, &buf) catch |err| {
        if (ctx.vm.pending_exception != null) return null;
        return err;
    };
    defer t.release(ctx);
    if (ctx.vm.pending_exception != null) return null;
    return (try ctx.vm.transientAdopted(try ctx.allocator.dupe(u8, t.bytes))).bytes();
}

// BIO_get_mem_data
pub fn bioMemData(bio: *c.BIO) []const u8 {
    var ptr: [*c]u8 = null;
    const len = c.BIO_ctrl(bio, c.BIO_CTRL_INFO, 0, @ptrCast(&ptr));
    if (ptr == null or len <= 0) return "";
    return ptr[0..@intCast(len)];
}

// BIO_new_mem_buf over php's string; its (int) length as php passes it
fn memBio(bytes: []const u8) ?*c.BIO {
    return c.BIO_new_mem_buf(bytes.ptr, @as(c_int, @truncate(@as(i64, @intCast(bytes.len)))));
}

// ---------------------------------------------------------------- config

// php_openssl_config_check_syntax
fn configCheckSyntax(ctx: *NativeContext, comptime section_label: []const u8, config_filename: ?[*:0]const u8, section: [*:0]const u8, config: ?*c.CONF) RuntimeError!bool {
    var v3ctx: c.X509V3_CTX = std.mem.zeroes(c.X509V3_CTX);
    c.X509V3_set_ctx(&v3ctx, null, null, null, null, c.X509V3_CTX_TEST);
    c.X509V3_set_nconf(&v3ctx, config);
    if (c.X509V3_EXT_add_nconf(config, &v3ctx, section, null) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Error loading {s} section {s} of {s}", .{ section_label, std.mem.span(section), std.mem.span(config_filename orelse "") });
        return false;
    }
    return true;
}

// php_openssl_conf_get_string: a missing value is no error
pub fn confGetString(conf: ?*c.CONF, group: ?[*:0]const u8, name: [*:0]const u8) ?[*:0]const u8 {
    _ = c.ERR_set_mark();
    const str = c.NCONF_get_string(conf, group, name);
    _ = c.ERR_pop_to_mark();
    return if (str) |s| @ptrCast(s) else null;
}

// php_openssl_conf_get_number
pub fn confGetNumber(conf: ?*c.CONF, group: ?[*:0]const u8, name: [*:0]const u8) c_long {
    var res: c_long = 0;
    _ = c.ERR_set_mark();
    _ = c.NCONF_get_number_e(conf, group, name, &res);
    _ = c.ERR_pop_to_mark();
    return res;
}

// php_openssl_add_oid_section
fn addOidSection(ctx: *NativeContext, req: *X509Request) RuntimeError!bool {
    const str = confGetString(req.req_config, null, "oid_section") orelse return true;
    const sktmp = c.NCONF_get_section(req.req_config, str) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Problem loading oid section {s}", .{std.mem.span(str)});
        return false;
    };
    const n = c.OPENSSL_sk_num(@ptrCast(sktmp));
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const cnf: *c.CONF_VALUE = @ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(sktmp), i).?));
        if (c.OBJ_sn2nid(cnf.name) == c.NID_undef and c.OBJ_ln2nid(cnf.name) == c.NID_undef and
            c.OBJ_create(cnf.value, cnf.name, cnf.name) == c.NID_undef)
        {
            storeErrors(ctx.vm);
            try warn(ctx, "Problem creating object {s}={s}", .{ std.mem.span(cnf.name), std.mem.span(cnf.value) });
            return false;
        }
    }
    return true;
}

// SET_OPTIONAL_STRING_ARG: the option when it is a string, else the default
fn optionalString(ctx: *NativeContext, optional_args: ?*PhpArray, key: []const u8, defval: ?[*:0]const u8) RuntimeError!?[*:0]const u8 {
    if (optional_args) |args| if (hashFind(args, key)) |item| if (item == .string) {
        return (try ctx.vm.transientZ(item.string.bytes())).ptr;
    };
    if (defval == null) storeErrors(ctx.vm);
    return defval;
}

// SET_OPTIONAL_LONG_ARG: (int) of an int option, as php casts
fn optionalLong(optional_args: ?*PhpArray, key: []const u8, defval: c_int) c_int {
    if (optional_args) |args| if (hashFind(args, key)) |item| if (item == .int) return @truncate(item.int);
    return defval;
}

// php_openssl_parse_config
pub fn parseConfig(ctx: *NativeContext, req: *X509Request, optional_args: ?*PhpArray) RuntimeError!bool {
    const default_conf = openssl.confFilename();
    const lc = openssl.libctx();
    req.config_filename = try optionalString(ctx, optional_args, "config", default_conf.ptr);
    req.section_name = try optionalString(ctx, optional_args, "config_section_name", "req");
    req.global_config = c.NCONF_new_ex(lc, null);
    if (c.NCONF_load(req.global_config, default_conf.ptr, null) == 0) storeErrors(ctx.vm);
    req.req_config = c.NCONF_new_ex(lc, null);
    if (c.NCONF_load(req.req_config, req.config_filename, null) == 0) return false;

    // read in the oids
    if (confGetString(req.req_config, null, "oid_file")) |str| {
        var path_buf: openssl.PathBuf = undefined;
        if (try openssl.checkPathEx(ctx, std.mem.span(str), &path_buf, 0, false, false, "oid_file")) |path| {
            if (c.BIO_new_file(path.ptr, bioModeR(c.PKCS7_BINARY))) |oid_bio| {
                _ = c.OBJ_create_objects(oid_bio);
                _ = c.BIO_free(oid_bio);
                storeErrors(ctx.vm);
            }
        }
    }
    if (!try addOidSection(ctx, req)) return false;
    req.digest_name = try optionalString(ctx, optional_args, "digest_alg", confGetString(req.req_config, req.section_name, "default_md"));
    req.extensions_section = try optionalString(ctx, optional_args, "x509_extensions", confGetString(req.req_config, req.section_name, "x509_extensions"));
    req.request_extensions_section = try optionalString(ctx, optional_args, "req_extensions", confGetString(req.req_config, req.section_name, "req_extensions"));
    req.priv_key_bits = optionalLong(optional_args, "private_key_bits", @truncate(confGetNumber(req.req_config, req.section_name, "default_bits")));
    req.priv_key_type = optionalLong(optional_args, "private_key_type", OPENSSL_KEYTYPE_DEFAULT);

    if (optional_args != null and hashFind(optional_args.?, "encrypt_key") != null) {
        const item = hashFind(optional_args.?, "encrypt_key").?;
        req.priv_key_encrypt = item == .bool and item.bool;
    } else {
        const str = confGetString(req.req_config, req.section_name, "encrypt_rsa_key") orelse
            confGetString(req.req_config, req.section_name, "encrypt_key");
        req.priv_key_encrypt = !(str != null and std.mem.eql(u8, std.mem.span(str.?), "no"));
    }

    req.priv_key_encrypt_cipher = null;
    if (req.priv_key_encrypt and optional_args != null) {
        if (hashFind(optional_args.?, "encrypt_key_cipher")) |item| if (item == .int) {
            req.priv_key_encrypt_cipher = v3.getEvpCipherFromAlgo(item.int) orelse {
                try warn(ctx, "Unknown cipher algorithm for private key", .{});
                return false;
            };
        };
    }

    // digest alg
    if (req.digest_name == null) req.digest_name = confGetString(req.req_config, req.section_name, "default_md");
    if (req.digest_name) |name| {
        if (std.mem.eql(u8, std.mem.span(name), "null")) {
            req.md_alg = c.EVP_md_null();
            req.digest = req.md_alg;
        } else {
            req.md_alg = v3.getEvpMdByName(name);
            req.digest = req.md_alg;
        }
    }
    if (req.md_alg == null) {
        req.md_alg = v3.getEvpMdByName("sha1");
        req.digest = req.md_alg;
        storeErrors(ctx.vm);
    }

    if (req.extensions_section) |section| {
        if (!try configCheckSyntax(ctx, "extensions_section", req.config_filename, section, req.req_config)) return false;
    }

    // the ec group curve name
    req.curve_name = c.NID_undef;
    if (optional_args) |args| if (hashFind(args, "curve_name")) |item| if (item == .string) {
        const name = try ctx.vm.transientZ(item.string.bytes());
        req.curve_name = c.OBJ_sn2nid(name.ptr);
        if (req.curve_name == c.NID_undef) {
            try warn(ctx, "Unknown elliptic curve (short) name {s}", .{std.mem.sliceTo(name, 0)});
            return false;
        }
    };

    // the string mask
    if (confGetString(req.req_config, req.section_name, "string_mask")) |str| {
        if (c.ASN1_STRING_set_default_mask_asc(str) == 0) {
            try warn(ctx, "Invalid global string mask setting {s}", .{std.mem.span(str)});
            return false;
        }
    }

    if (req.request_extensions_section) |section| {
        if (!try configCheckSyntax(ctx, "request_extensions_section", req.config_filename, section, req.req_config)) return false;
    }
    return true;
}

// php_openssl_dispose_config
pub fn disposeConfig(req: *X509Request) void {
    if (req.priv_key) |k| {
        c.EVP_PKEY_free(k);
        req.priv_key = null;
    }
    if (req.global_config) |conf| {
        c.NCONF_free(conf);
        req.global_config = null;
    }
    if (req.req_config) |conf| {
        c.NCONF_free(conf);
        req.req_config = null;
    }
    if (req.md_alg) |md| if (md != c.EVP_md_null()) v3.releaseEvpMd(md);
    v3.releaseEvpCipher(req.priv_key_encrypt_cipher);
}

// php_openssl_load_rand_file: openssl 3 seeds itself; a missing state file
// only matters when its pool has nothing
fn loadRandFile(ctx: *NativeContext, file_in: ?[*:0]const u8, seeded: *bool) RuntimeError!void {
    var buffer: [open_basedir_max]u8 = undefined;
    seeded.* = false;
    const file: ?[*:0]const u8 = file_in orelse blk: {
        const f = c.RAND_file_name(&buffer, buffer.len);
        break :blk if (f) |p| @ptrCast(p) else null;
    };
    if (file == null or c.RAND_load_file(file, -1) < 0) {
        if (c.RAND_status() == 0) {
            storeErrors(ctx.vm);
            try warn(ctx, "Unable to load random state; not enough random data!", .{});
        }
        return;
    }
    seeded.* = true;
}

const open_basedir_max = @import("../open_basedir.zig").max_path;

// php_openssl_write_rand_file
fn writeRandFile(ctx: *NativeContext, file_in: ?[*:0]const u8, seeded: bool) RuntimeError!void {
    // a seed file never read isn't written back with low entropy
    if (!seeded) return;
    var buffer: [open_basedir_max]u8 = undefined;
    const file: ?[*:0]const u8 = file_in orelse blk: {
        const f = c.RAND_file_name(&buffer, buffer.len);
        break :blk if (f) |p| @ptrCast(p) else null;
    };
    if (file == null or c.RAND_write_file(file) < 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to write random state", .{});
    }
}

// ---------------------------------------------------------------- certificates

// php_openssl_x509_from_str: a "file://" path or the certificate's PEM
pub fn x509FromStr(ctx: *NativeContext, cert_str: []const u8, arg_num: usize, is_from_array: bool, option_name: ?[]const u8) RuntimeError!?*c.X509 {
    var cert: ?*c.X509 = null;
    var in: ?*c.BIO = null;
    if (cert_str.len > 7 and std.mem.startsWith(u8, cert_str, "file://")) {
        var path_buf: openssl.PathBuf = undefined;
        const path = try openssl.checkPathEx(ctx, cert_str, &path_buf, arg_num, true, is_from_array, option_name) orelse return null;
        in = c.BIO_new_file(path.ptr, bioModeR(c.PKCS7_BINARY));
        if (in == null) {
            storeErrors(ctx.vm);
            return null;
        }
        cert = v3.pemReadBioX509(in.?);
    } else {
        in = memBio(cert_str);
        if (in == null) {
            storeErrors(ctx.vm);
            return null;
        }
        cert = v3.pemReadAsn1BioX509(in.?);
    }
    if (c.BIO_free(in) == 0) storeErrors(ctx.vm);
    if (cert == null) {
        storeErrors(ctx.vm);
        return null;
    }
    return cert;
}

// a certificate and whether the caller frees it: a string makes a new
// one, an OpenSSLCertificate lends its own
pub const Cert = struct { x509: *c.X509, owned: bool };

pub fn freeCert(cert: ?Cert) void {
    if (cert) |x| if (x.owned) c.X509_free(x.x509);
}

// php_openssl_x509_from_param
pub fn x509FromParam(ctx: *NativeContext, param: openssl.ObjOrStr, arg_num: usize) RuntimeError!?Cert {
    switch (param) {
        .obj => |o| return .{ .x509 = openssl.certificateOf(o) orelse return null, .owned = false },
        .str => |s| return .{ .x509 = try x509FromStr(ctx, s, arg_num, false, null) orelse return null, .owned = true },
    }
}

// php_openssl_x509_from_zval
pub fn x509FromZval(ctx: *NativeContext, val: Value, arg_num: usize, is_from_array: bool, option_name: ?[]const u8) RuntimeError!?Cert {
    if (openssl.isCertificate(val)) return .{ .x509 = openssl.certificateOf(val.object) orelse return null, .owned = false };
    const str = try tryGetString(ctx, val) orelse return null;
    return .{ .x509 = try x509FromStr(ctx, str, arg_num, is_from_array, option_name) orelse return null, .owned = true };
}

// add_assoc_stringl with a key the array keeps its own copy of
pub fn setCopied(a: std.mem.Allocator, arr: *PhpArray, key: []const u8, bytes: []const u8) RuntimeError!void {
    const v = try Value.String.create(a, bytes);
    defer v.release();
    try arr.setCopiedKey(a, key, .{ .string = v });
}

// php_openssl_add_assoc_name_entry: the name's entries by (short) name, a
// name met again turning into a list. key null adds them to val itself
pub fn addAssocNameEntry(ctx: *NativeContext, val: *PhpArray, key: ?[]const u8, name: ?*const c.X509_NAME, shortname: bool) RuntimeError!void {
    const a = ctx.allocator;
    const subitem = if (key != null) try ctx.createArray() else val;
    const count = c.X509_NAME_entry_count(name);
    var i: c_int = 0;
    while (i < count) : (i += 1) {
        const ne = c.X509_NAME_get_entry(name, i);
        const nid = c.OBJ_obj2nid(c.X509_NAME_ENTRY_get_object(ne));
        const sname_ptr = if (shortname) c.OBJ_nid2sn(nid) else c.OBJ_nid2ln(nid);
        const sname: []const u8 = if (sname_ptr != null) std.mem.span(sname_ptr) else "";
        const str = c.X509_NAME_ENTRY_get_data(ne);
        var to_add_buf: [*c]u8 = null;
        defer if (to_add_buf != null) c.CRYPTO_free(to_add_buf, "", 0);
        var to_add: [*c]const u8 = null;
        var to_add_len: c_int = 0;
        if (c.ASN1_STRING_type(str) != c.V_ASN1_UTF8STRING) {
            // ASN1_STRING_to_UTF8 copies the converted data
            to_add_len = c.ASN1_STRING_to_UTF8(&to_add_buf, str);
            to_add = to_add_buf;
        } else {
            to_add = c.ASN1_STRING_get0_data(str);
            to_add_len = c.ASN1_STRING_length(str);
        }
        if (to_add_len == -1) {
            storeErrors(ctx.vm);
            continue;
        }
        const bytes: []const u8 = if (to_add_len > 0 and to_add != null) to_add[0..@intCast(to_add_len)] else "";
        const k: PhpArray.Key = .{ .string = Value.String.borrowed(sname) };
        if (subitem.getPtr(k)) |e| {
            if (e.value == .array) {
                try e.value.array.appendCopiedString(a, bytes);
            } else if (e.value == .string) {
                const tmp = try ctx.createArray();
                try tmp.append(a, e.value);
                try tmp.appendCopiedString(a, bytes);
                try subitem.setCopiedKey(a, sname, .{ .array = tmp });
            }
        } else {
            try setCopied(a, subitem, sname, bytes);
        }
    }
    if (key) |k| try val.set(a, .{ .string = Value.String.borrowed(k) }, .{ .array = subitem });
}

// php_openssl_add_assoc_asn1_string
pub fn addAssocAsn1String(ctx: *NativeContext, val: *PhpArray, key: []const u8, str: anytype) RuntimeError!void {
    const len = c.ASN1_STRING_length(str);
    const data = c.ASN1_STRING_get0_data(str);
    const bytes: []const u8 = if (len > 0 and data != null) data[0..@intCast(len)] else "";
    try setCopied(ctx.allocator, val, key, bytes);
}

// C's atoi: leading space, a sign, then digits
fn atoi(s: []const u8) c_int {
    var i: usize = 0;
    while (i < s.len and (s[i] == ' ' or (s[i] >= '\t' and s[i] <= '\r'))) i += 1;
    var neg = false;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) {
        neg = s[i] == '-';
        i += 1;
    }
    var n: c_int = 0;
    while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) n = n *% 10 +% @as(c_int, s[i] - '0');
    return if (neg) -%n else n;
}

// days from 1970-01-01 to a civil date, its month out of range carried
// into the year as mktime normalizes it
fn daysFromCivil(year_in: i64, month0_in: i64, day: i64) i64 {
    var year = year_in + @divFloor(month0_in, 12);
    const m = @mod(month0_in, 12) + 1;
    if (m <= 2) year -= 1;
    const era = @divFloor(year, 400);
    const yoe = year - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

// php_openssl_asn1_time_to_time_t: the fields read back to front with
// atoi; mktime plus the zone's offset is the utc time
pub fn asn1TimeToTimeT(ctx: *NativeContext, timestr: anytype) RuntimeError!i64 {
    const typ = c.ASN1_STRING_type(timestr);
    if (typ != c.V_ASN1_UTCTIME and typ != c.V_ASN1_GENERALIZEDTIME) {
        try warn(ctx, "Illegal ASN1 data type for timestamp", .{});
        return -1;
    }
    const len: usize = @intCast(@max(c.ASN1_STRING_length(timestr), 0));
    const data_ptr = c.ASN1_STRING_get0_data(timestr);
    const data: []const u8 = if (len > 0 and data_ptr != null) data_ptr[0..len] else "";
    if (std.mem.indexOfScalar(u8, data, 0) != null) {
        try warn(ctx, "Illegal length in timestamp", .{});
        return -1;
    }
    if (len < 13 or (typ == c.V_ASN1_GENERALIZEDTIME and len < 15)) {
        try warn(ctx, "Unable to parse time string {s} correctly", .{data});
        return -1;
    }
    // each field ends where the one after it was cut off
    var end = len;
    var pos = len - 3;
    const sec = atoi(data[pos..end]);
    end = pos;
    pos -= 2;
    const min = atoi(data[pos..end]);
    end = pos;
    pos -= 2;
    const hour = atoi(data[pos..end]);
    end = pos;
    pos -= 2;
    const mday = atoi(data[pos..end]);
    end = pos;
    pos -= 2;
    const mon = atoi(data[pos..end]) - 1;
    end = pos;
    var year: c_int = 0;
    if (typ == c.V_ASN1_UTCTIME) {
        pos -= 2;
        year = atoi(data[pos..end]);
        if (year < 68) year += 100;
    } else {
        pos -= 4;
        year = atoi(data[pos..end]) - 1900;
    }
    const days = daysFromCivil(@as(i64, year) + 1900, mon, mday);
    return days * 86400 + @as(i64, hour) * 3600 + @as(i64, min) * 60 + sec;
}

// php_openssl_x509_fingerprint: the digest, raw or in lowercase hex. a
// TLS stream's check warns on the stream, anything else names the function
pub fn x509Fingerprint(ctx: *NativeContext, peer: *c.X509, method: []const u8, raw: bool, stream: ?*value_mod.PhpObject) RuntimeError!?Value.String {
    const xp_ssl = @import("../xp_ssl.zig");
    const mdtype = v3.getEvpMdByName(try ctx.vm.transientZ(method)) orelse {
        if (stream) |obj| try xp_ssl.warn(ctx, obj, .Generic, "Unknown digest algorithm", .{}) else try warn(ctx, "Unknown digest algorithm", .{});
        return null;
    };
    defer v3.releaseEvpMd(mdtype);
    var md: [c.EVP_MAX_MD_SIZE]u8 = undefined;
    var n: c_uint = 0;
    if (c.X509_digest(peer, mdtype, &md, &n) == 0) {
        storeErrors(ctx.vm);
        if (stream) |obj| try xp_ssl.warn(ctx, obj, .EncodingFailed, "Could not generate signature", .{}) else try warn(ctx, "Could not generate signature", .{});
        return null;
    }
    const bytes = md[0..n];
    if (raw) return try Value.String.create(ctx.allocator, bytes);
    const hex = try ctx.allocator.alloc(u8, bytes.len * 2);
    const digits = "0123456789abcdef";
    for (bytes, 0..) |b, i| {
        hex[i * 2] = digits[b >> 4];
        hex[i * 2 + 1] = digits[b & 0xf];
    }
    return try Value.String.adopt(ctx.allocator, hex);
}

// ASN1_ITEM_ptr: openssl 3 hands an item out through a function
fn asn1ItemPtr(it: anytype) ?*const c.ASN1_ITEM {
    return switch (@typeInfo(@typeInfo(@TypeOf(it)).pointer.child)) {
        .@"fn" => it(),
        else => it,
    };
}

fn bioPutAsn1(bio: *c.BIO, prefix: [*:0]const u8, as: anytype) void {
    _ = c.BIO_puts(bio, prefix);
    _ = c.BIO_write(bio, c.ASN1_STRING_get0_data(as), c.ASN1_STRING_length(as));
}

// openssl_x509v3_subjectAltName (CVE-2013-4073): email, DNS and URI names
// written out whole, NUL bytes included, the rest through openssl's printer
pub fn x509v3SubjectAltName(ctx: *NativeContext, bio: *c.BIO, extension: anytype) c_int {
    const method = c.X509V3_EXT_get(extension) orelse return -1;
    const extension_data = c.X509_EXTENSION_get_data(extension);
    var p: [*c]const u8 = c.ASN1_STRING_get0_data(extension_data);
    const length: c_long = c.ASN1_STRING_length(extension_data);
    const names: ?*c.GENERAL_NAMES = if (method.*.it) |it|
        @ptrCast(c.ASN1_item_d2i(null, &p, length, asn1ItemPtr(it)))
    else if (method.*.d2i) |d2i|
        @ptrCast(@alignCast(d2i(null, &p, length)))
    else
        null;
    if (names == null) {
        storeErrors(ctx.vm);
        return -1;
    }
    const num = c.OPENSSL_sk_num(@ptrCast(names));
    var i: c_int = 0;
    while (i < num) : (i += 1) {
        const name: *c.GENERAL_NAME = @ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(names), i).?));
        switch (name.type) {
            c.GEN_EMAIL => bioPutAsn1(bio, "email:", name.d.rfc822Name),
            c.GEN_DNS => bioPutAsn1(bio, "DNS:", name.d.dNSName),
            c.GEN_URI => bioPutAsn1(bio, "URI:", name.d.uniformResourceIdentifier),
            // GEN_OTHERNAME, GEN_X400, GEN_EDIPARTY, GEN_DIRNAME, GEN_IPADD, GEN_RID
            else => _ = c.GENERAL_NAME_print(bio, name),
        }
        if (i < num - 1) _ = c.BIO_puts(bio, ", ");
    }
    c.GENERAL_NAMES_free(names);
    return 0;
}

pub const X509Stack = c.struct_stack_st_X509;

pub fn skX509Num(sk: ?*X509Stack) c_int {
    return c.OPENSSL_sk_num(@ptrCast(sk));
}

pub fn skX509Value(sk: ?*X509Stack, i: c_int) ?*c.X509 {
    return @ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(sk), i)));
}

pub fn skX509Pop(sk: ?*X509Stack) ?*c.X509 {
    return @ptrCast(@alignCast(c.OPENSSL_sk_pop(@ptrCast(sk))));
}

// php_openssl_sk_X509_free, sk_X509_pop_free(sk, X509_free)
pub fn skX509Free(sk: ?*X509Stack) void {
    const s = sk orelse return;
    while (skX509Pop(s)) |x| c.X509_free(x);
    c.OPENSSL_sk_free(@ptrCast(s));
}

fn skX509NewNull() ?*X509Stack {
    return @ptrCast(c.OPENSSL_sk_new_null());
}

// php_openssl_load_all_certs_from_file: the certificates of a PEM file
pub fn loadAllCertsFromFile(ctx: *NativeContext, cert_file: []const u8, arg_num: usize) RuntimeError!?*X509Stack {
    var path_buf: openssl.PathBuf = undefined;
    const cert_path = try openssl.checkPath(ctx, cert_file, &path_buf, arg_num) orelse return null;
    const in = c.BIO_new_file(cert_path.ptr, bioModeR(c.PKCS7_BINARY)) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Error opening the file, {s}", .{cert_path});
        return null;
    };
    defer _ = c.BIO_free(in);
    // a stack of x509/crl/pkey sets
    const sk = v3.pemReadBioX509Info(in) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Error reading the file, {s}", .{cert_path});
        return null;
    };
    defer c.OPENSSL_sk_free(@ptrCast(sk));
    const stack: *X509Stack = @ptrCast(c.OPENSSL_sk_new_reserve(null, c.OPENSSL_sk_num(@ptrCast(sk))) orelse {
        storeErrors(ctx.vm);
        return null;
    });
    // pull the certificates out
    while (c.OPENSSL_sk_num(@ptrCast(sk)) > 0) {
        const xi: *c.X509_INFO = @ptrCast(@alignCast(c.OPENSSL_sk_shift(@ptrCast(sk)).?));
        if (xi.x509 != null) {
            _ = c.OPENSSL_sk_push(@ptrCast(stack), xi.x509);
            xi.x509 = null;
        }
        c.X509_INFO_free(xi);
    }
    if (skX509Num(stack) == 0) {
        try warn(ctx, "No certificates in file, {s}", .{cert_path});
        c.OPENSSL_sk_free(@ptrCast(stack));
        return null;
    }
    return stack;
}

// php_openssl_check_cert
pub fn checkCert(ctx: *NativeContext, store: *c.X509_STORE, x: *c.X509, untrustedchain: ?*X509Stack, purpose: c_int) RuntimeError!c_int {
    const csc = c.X509_STORE_CTX_new() orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Memory allocation failure", .{});
        return 0;
    };
    defer c.X509_STORE_CTX_free(csc);
    if (c.X509_STORE_CTX_init(csc, store, x, untrustedchain) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Certificate store initialization failed", .{});
        return 0;
    }
    if (purpose >= 0 and c.X509_STORE_CTX_set_purpose(csc, purpose) == 0) storeErrors(ctx.vm);
    const ret = c.X509_verify_cert(csc);
    if (ret < 0) storeErrors(ctx.vm);
    return ret;
}

// php_openssl_setup_verify: a store of the files and directories calist
// names, openssl's defaults for whichever kind it named none of
pub fn setupVerify(ctx: *NativeContext, calist: ?*PhpArray, arg_num: usize) RuntimeError!?*c.X509_STORE {
    const store = c.X509_STORE_new() orelse {
        storeErrors(ctx.vm);
        return null;
    };
    var ndirs: usize = 0;
    var nfiles: usize = 0;
    if (calist) |list| {
        for (list.entries.items) |e| {
            const item = if (e.ref) |cell| cell.* else e.value;
            const str = try tryGetString(ctx, item) orelse {
                c.X509_STORE_free(store);
                return null;
            };
            var path_buf: openssl.PathBuf = undefined;
            const file_path = try openssl.checkPathEx(ctx, str, &path_buf, arg_num, false, true, null) orelse continue;
            const st = std.Io.Dir.cwd().statFile(platform.io, file_path, .{}) catch {
                try warn(ctx, "Unable to stat {s}", .{file_path});
                continue;
            };
            if (st.kind == .file) {
                const file_lookup = c.X509_STORE_add_lookup(store, c.X509_LOOKUP_file());
                if (file_lookup == null or c.X509_LOOKUP_ctrl(file_lookup, c.X509_L_FILE_LOAD, file_path.ptr, c.X509_FILETYPE_PEM, null) == 0) {
                    storeErrors(ctx.vm);
                    try warn(ctx, "Error loading file {s}", .{file_path});
                } else nfiles += 1;
            } else {
                const dir_lookup = c.X509_STORE_add_lookup(store, c.X509_LOOKUP_hash_dir());
                if (dir_lookup == null or c.X509_LOOKUP_ctrl(dir_lookup, c.X509_L_ADD_DIR, file_path.ptr, c.X509_FILETYPE_PEM, null) == 0) {
                    storeErrors(ctx.vm);
                    try warn(ctx, "Error loading directory {s}", .{file_path});
                } else ndirs += 1;
            }
        }
    }
    if (nfiles == 0) {
        const file_lookup = c.X509_STORE_add_lookup(store, c.X509_LOOKUP_file());
        if (file_lookup == null or c.X509_LOOKUP_ctrl(file_lookup, c.X509_L_FILE_LOAD, null, c.X509_FILETYPE_DEFAULT, null) == 0) storeErrors(ctx.vm);
    }
    if (ndirs == 0) {
        const dir_lookup = c.X509_STORE_add_lookup(store, c.X509_LOOKUP_hash_dir());
        if (dir_lookup == null or c.X509_LOOKUP_ctrl(dir_lookup, c.X509_L_ADD_DIR, null, c.X509_FILETYPE_DEFAULT, null) == 0) storeErrors(ctx.vm);
    }
    return store;
}

const PushResult = enum { ok, unreadable, push_failed };

// one certificate pushed onto sk, a lent one as its own copy
fn pushCert(ctx: *NativeContext, sk: *X509Stack, val: Value, arg_num: usize, is_from_array: bool, option_name: ?[]const u8) RuntimeError!PushResult {
    const cert = try x509FromZval(ctx, val, arg_num, is_from_array, option_name) orelse return .unreadable;
    var x = cert.x509;
    if (!cert.owned) {
        x = c.X509_dup(x) orelse {
            storeErrors(ctx.vm);
            return .unreadable;
        };
    }
    if (c.OPENSSL_sk_push(@ptrCast(sk), x) <= 0) {
        c.X509_free(x);
        return .push_failed;
    }
    return .ok;
}

// php_openssl_array_to_X509_sk: an array of certificates or one; one that
// can't be read ends the list where it is, as php's does
pub fn arrayToX509Sk(ctx: *NativeContext, zcerts: Value, arg_num: usize, option_name: ?[]const u8) RuntimeError!?*X509Stack {
    const sk = skX509NewNull() orelse return null;
    errdefer skX509Free(sk);
    if (zcerts == .array) {
        for (zcerts.array.entries.items) |e| {
            const v = if (e.ref) |cell| cell.* else e.value;
            switch (try pushCert(ctx, sk, v, arg_num, true, option_name)) {
                .ok => {},
                .unreadable => return sk,
                .push_failed => {
                    storeErrors(ctx.vm);
                    skX509Free(sk);
                    return null;
                },
            }
        }
    } else switch (try pushCert(ctx, sk, zcerts, arg_num, false, option_name)) {
        .ok, .unreadable => {},
        .push_failed => {
            storeErrors(ctx.vm);
            skX509Free(sk);
            return null;
        },
    }
    return sk;
}

// the recipients openssl_pkcs7_encrypt and openssl_cms_encrypt take: a
// certificate or an array of them, null when one can't be had
pub fn recipientCerts(ctx: *NativeContext, zrecipcerts: Value, arg_num: usize) RuntimeError!?*X509Stack {
    const sk = skX509NewNull() orelse return null;
    errdefer skX509Free(sk);
    if (zrecipcerts == .array) {
        for (zrecipcerts.array.entries.items) |e| {
            const v = if (e.ref) |cell| cell.* else e.value;
            switch (try pushCert(ctx, sk, v, arg_num, true, null)) {
                .ok => {},
                .unreadable, .push_failed => {
                    skX509Free(sk);
                    return null;
                },
            }
        }
    } else if (try pushCert(ctx, sk, zrecipcerts, arg_num, false, null) != .ok) {
        skX509Free(sk);
        return null;
    }
    return sk;
}

// ---------------------------------------------------------------- requests

// php_openssl_csr_add_subj_entry
fn csrAddSubjEntry(ctx: *NativeContext, item: Value, subj: *c.X509_NAME, nid: c_int) RuntimeError!bool {
    const str = try tryGetString(ctx, item) orelse return false;
    const z = try ctx.vm.transientZ(str);
    if (c.X509_NAME_add_entry_by_NID(subj, nid, c.MBSTRING_UTF8, z.ptr, -1, -1, 0) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "dn: add_entry_by_NID {d} -> {s} (failed; check error queue and value of string_mask OpenSSL option if illegal characters are reported)", .{ nid, std.mem.sliceTo(z, 0) });
        return false;
    }
    return true;
}

// an element as ZEND_HASH_FOREACH_VAL hands it over: a php reference
// stays one, which no type check takes for an array
fn foreachVal(e: anytype) struct { value: Value, is_ref: bool } {
    if (e.ref) |cell| return .{ .value = cell.*, .is_ref = true };
    return .{ .value = e.value, .is_ref = false };
}

// php_openssl_csr_make: the request's subject from dn and the config's
// defaults, its attributes, its public key
pub fn csrMake(ctx: *NativeContext, req: *X509Request, csr: *c.X509_REQ, dn: *PhpArray, attribs: ?*PhpArray) RuntimeError!bool {
    const dn_sect = c.NCONF_get_string(req.req_config, req.section_name, "distinguished_name") orelse {
        storeErrors(ctx.vm);
        return false;
    };
    const dn_sk = c.NCONF_get_section(req.req_config, dn_sect) orelse {
        storeErrors(ctx.vm);
        return false;
    };
    var attr_sk: ?*c.struct_stack_st_CONF_VALUE = null;
    if (confGetString(req.req_config, req.section_name, "attributes")) |attr_sect| {
        attr_sk = c.NCONF_get_section(req.req_config, attr_sect) orelse {
            storeErrors(ctx.vm);
            return false;
        };
    }
    // version 1
    if (c.X509_REQ_set_version(csr, 0) == 0) {
        storeErrors(ctx.vm);
        return false;
    }
    const subj = c.X509_NAME_new() orelse {
        storeErrors(ctx.vm);
        return false;
    };
    defer c.X509_NAME_free(subj);

    // the values of the dn hash
    for (dn.entries.items) |e| {
        if (e.key != .string) continue;
        const key = try ctx.vm.transientZ(e.key.string.bytes());
        const nid = c.OBJ_txt2nid(key.ptr);
        if (nid == c.NID_undef) {
            try warn(ctx, "dn: {s} is not a recognized name", .{std.mem.sliceTo(key, 0)});
            continue;
        }
        const item = foreachVal(e);
        if (item.value == .array and !item.is_ref) {
            for (item.value.array.entries.items) |sub| {
                if (!try csrAddSubjEntry(ctx, foreachVal(sub).value, subj, nid)) return false;
            }
        } else if (!try csrAddSubjEntry(ctx, item.value, subj, nid)) return false;
    }

    // then the config file's defaults
    const n = c.OPENSSL_sk_num(@ptrCast(dn_sk));
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const v: *c.CONF_VALUE = @ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(dn_sk), i).?));
        const full = std.mem.span(v.name);
        const suffix = "_default";
        if (full.len < suffix.len + 1) continue;
        var len = full.len - suffix.len;
        if (!std.mem.eql(u8, full[len..], suffix)) continue;
        if (len > 200) len = 200;
        var buffer: [200 + 1]u8 = undefined;
        @memcpy(buffer[0..len], full[0..len]);
        buffer[len] = 0;
        // skip past any leading "X." "X:" "X," to allow several instances
        var type_start: usize = 0;
        for (buffer[0..len], 0..) |ch, j| {
            if (ch == ':' or ch == ',' or ch == '.') {
                if (j + 1 < len) type_start = j + 1;
                break;
            }
        }
        const typ: [*:0]const u8 = @ptrCast(&buffer[type_start]);
        // a field the dn set already is left alone
        const nid = c.OBJ_txt2nid(typ);
        if (c.X509_NAME_get_index_by_NID(subj, nid, -1) >= 0) continue;
        if (c.X509_NAME_add_entry_by_txt(subj, typ, c.MBSTRING_UTF8, v.value, -1, -1, 0) == 0) {
            storeErrors(ctx.vm);
            try warn(ctx, "add_entry_by_txt {s} -> {s} (failed)", .{ std.mem.span(typ), std.mem.span(v.value) });
            return false;
        }
        if (c.X509_NAME_entry_count(subj) == 0) {
            try warn(ctx, "No objects specified in config file", .{});
            return false;
        }
    }
    if (c.X509_REQ_set_subject_name(csr, subj) == 0) {
        storeErrors(ctx.vm);
        return false;
    }

    if (attribs) |attrs| {
        for (attrs.entries.items) |e| {
            if (e.key != .string) {
                try warn(ctx, "attributes: numeric fild names are not supported", .{});
                continue;
            }
            const key = try ctx.vm.transientZ(e.key.string.bytes());
            const nid = c.OBJ_txt2nid(key.ptr);
            if (nid == c.NID_undef) {
                try warn(ctx, "attributes: {s} is not a recognized attribute name", .{std.mem.sliceTo(key, 0)});
                continue;
            }
            const str = try tryGetString(ctx, foreachVal(e).value) orelse return false;
            if (c.X509_REQ_add1_attr_by_NID(csr, nid, c.MBSTRING_UTF8, str.ptr, @truncate(@as(i64, @intCast(str.len)))) == 0) {
                storeErrors(ctx.vm);
                try warn(ctx, "attributes: add_attr_by_NID {d} -> {s} (failed)", .{ nid, std.mem.sliceTo(str, 0) });
                return false;
            }
        }
        const an = c.OPENSSL_sk_num(@ptrCast(attr_sk));
        var j: c_int = 0;
        while (j < an) : (j += 1) {
            const v: *c.CONF_VALUE = @ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(attr_sk), j).?));
            // an attribute already set is left alone
            const nid = c.OBJ_txt2nid(v.name);
            if (c.X509_REQ_get_attr_by_NID(csr, nid, -1) >= 0) continue;
            if (c.X509_REQ_add1_attr_by_txt(csr, v.name, c.MBSTRING_UTF8, v.value, -1) == 0) {
                storeErrors(ctx.vm);
                try warn(ctx, "add1_attr_by_txt {s} -> {s} (failed; check error queue and value of string_mask OpenSSL option if illegal characters are reported)", .{ std.mem.span(v.name), std.mem.span(v.value) });
                return false;
            }
        }
    }
    if (c.X509_REQ_set_pubkey(csr, req.priv_key) == 0) storeErrors(ctx.vm);
    return true;
}

// php_openssl_csr_from_str
pub fn csrFromStr(ctx: *NativeContext, csr_str: []const u8, arg_num: usize) RuntimeError!?*c.X509_REQ {
    var in: ?*c.BIO = null;
    if (csr_str.len > 7 and std.mem.startsWith(u8, csr_str, "file://")) {
        var path_buf: openssl.PathBuf = undefined;
        const path = try openssl.checkPathStr(ctx, csr_str, &path_buf, arg_num) orelse return null;
        in = c.BIO_new_file(path.ptr, bioModeR(c.PKCS7_BINARY));
    } else {
        in = memBio(csr_str);
    }
    const bio = in orelse {
        storeErrors(ctx.vm);
        return null;
    };
    defer _ = c.BIO_free(bio);
    const csr = v3.pemReadBioX509Req(bio);
    if (csr == null) storeErrors(ctx.vm);
    return csr;
}

// a request and whether the caller frees it
pub const Csr = struct { csr: *c.X509_REQ, owned: bool };

pub fn freeCsr(csr: ?Csr) void {
    if (csr) |r| if (r.owned) c.X509_REQ_free(r.csr);
}

// php_openssl_csr_from_param
pub fn csrFromParam(ctx: *NativeContext, param: openssl.ObjOrStr, arg_num: usize) RuntimeError!?Csr {
    switch (param) {
        .obj => |o| return .{ .csr = openssl.requestOf(o) orelse return null, .owned = false },
        .str => |s| return .{ .csr = try csrFromStr(ctx, s, arg_num) orelse return null, .owned = true },
    }
}

// ---------------------------------------------------------------- keys

// php_openssl_extract_public_key: the public half, through PEM
pub fn extractPublicKey(priv_key: *c.EVP_PKEY) ?*c.EVP_PKEY {
    const bio = c.BIO_new(c.BIO_s_mem());
    if (bio == null or c.PEM_write_bio_PUBKEY(bio, priv_key) == 0) {
        _ = c.BIO_free(bio);
        return null;
    }
    defer _ = c.BIO_free(bio);
    return v3.pemReadBioPublicKey(bio.?);
}

// struct php_openssl_pem_password
const PemPassword = struct { key: []const u8 };

// php_openssl_pem_password_cb
fn pemPasswordCb(buf: [*c]u8, size: c_int, _: c_int, userdata: ?*anyopaque) callconv(.c) c_int {
    const password: *const PemPassword = @ptrCast(@alignCast(userdata orelse return -1));
    const len: c_int = @intCast(@min(password.key.len, @as(usize, @intCast(@max(size, 0)))));
    @memcpy(buf[0..@intCast(len)], password.key[0..@intCast(len)]);
    return len;
}

// php_openssl_pkey_from_zval: a key from an OpenSSLAsymmetricKey, an
// OpenSSLCertificate (its public key), a PEM string, a "file://" path, or
// [key, passphrase]. the caller frees the key it gets
pub fn pkeyFromZval(ctx: *NativeContext, val_in: Value, public_key: bool, passphrase_in: ?[]const u8, arg_num: usize) RuntimeError!?*c.EVP_PKEY {
    var val = val_in;
    var passphrase = passphrase_in;
    var key: ?*c.EVP_PKEY = null;
    var cert: ?*c.X509 = null;
    var free_cert = false;

    if (val == .array) {
        const arr = val.array;
        const zphrase = hashIndexFind(arr, 1) orelse {
            try ctx.vm.setPendingException("ValueError", "Key array must be of the form array(0 => key, 1 => phrase)");
            return null;
        };
        passphrase = try tryGetString(ctx, zphrase) orelse return null;
        val = hashIndexFind(arr, 0) orelse {
            try ctx.vm.setPendingException("ValueError", "Key array must be of the form array(0 => key, 1 => phrase)");
            return null;
        };
    }

    if (openssl.isPkey(val)) {
        const obj = val.object;
        const k = openssl.pkeyOf(obj) orelse return null;
        const is_priv = openssl.pkeyIsPrivate(obj);
        // check whether it is actually a private key if requested
        if (!public_key and !is_priv) {
            try warn(ctx, "Supplied key param is a public key", .{});
            return null;
        }
        if (public_key and is_priv) {
            try warn(ctx, "Don't know how to get public key from this private key", .{});
            return null;
        }
        _ = c.EVP_PKEY_up_ref(k);
        return k;
    } else if (openssl.isCertificate(val)) {
        cert = openssl.certificateOf(val.object);
    } else {
        // only a string or an object becomes one; anything else is no key
        if (val != .string and val != .object) return null;
        const val_str = try tryGetString(ctx, val) orelse return null;
        var is_file = false;
        var path_buf: openssl.PathBuf = undefined;
        var file_path: [:0]const u8 = "";
        if (val_str.len > 7 and std.mem.startsWith(u8, val_str, "file://")) {
            file_path = try openssl.checkPathStr(ctx, val_str, &path_buf, arg_num) orelse return null;
            is_file = true;
        }
        if (public_key) {
            // an X509 file or certificate of some kind holds the key
            openssl.errorsSetMark(ctx.vm);
            cert = try x509FromStr(ctx, val_str, arg_num, false, null);
            if (cert != null) {
                free_cert = true;
            } else {
                // not a certificate: a public key
                openssl.errorsRestoreMark(ctx.vm);
                const in = (if (is_file) c.BIO_new_file(file_path.ptr, bioModeR(c.PKCS7_BINARY)) else memBio(val_str)) orelse {
                    storeErrors(ctx.vm);
                    return null;
                };
                key = v3.pemReadBioPublicKey(in);
                _ = c.BIO_free(in);
            }
        } else {
            const in = (if (is_file) c.BIO_new_file(file_path.ptr, bioModeR(c.PKCS7_BINARY)) else memBio(val_str)) orelse return null;
            if (passphrase) |pw| {
                var password = PemPassword{ .key = pw };
                key = v3.pemReadBioPrivateKey(in, pemPasswordCb, &password);
            } else {
                key = v3.pemReadBioPrivateKey(in, null, null);
            }
            _ = c.BIO_free(in);
        }
    }

    if (key == null) {
        storeErrors(ctx.vm);
        if (public_key) if (cert) |x| {
            // the public key of the certificate
            key = c.X509_get_pubkey(x);
            if (key == null) storeErrors(ctx.vm);
        };
    }
    if (free_cert) c.X509_free(cert);
    return key;
}

// php_openssl_pkey_derive: the shared secret of key and peer_key, its
// length openssl's unless one is asked for
pub fn pkeyDerive(ctx: *NativeContext, key: *c.EVP_PKEY, peer_key: *c.EVP_PKEY, requested_key_size: usize) RuntimeError!?Value.String {
    var key_size = requested_key_size;
    const pctx = c.EVP_PKEY_CTX_new(key, null) orelse return null;
    defer c.EVP_PKEY_CTX_free(pctx);
    if (c.EVP_PKEY_derive_init(pctx) <= 0 or
        c.EVP_PKEY_derive_set_peer(pctx, peer_key) <= 0 or
        (key_size == 0 and c.EVP_PKEY_derive(pctx, null, &key_size) <= 0))
    {
        storeErrors(ctx.vm);
        return null;
    }
    const buf = try ctx.allocator.alloc(u8, key_size);
    if (c.EVP_PKEY_derive(pctx, buf.ptr, &key_size) <= 0) {
        std.crypto.secureZero(u8, buf);
        ctx.allocator.free(buf);
        storeErrors(ctx.vm);
        return null;
    }
    if (key_size == buf.len) return try Value.String.adopt(ctx.allocator, buf);
    defer {
        std.crypto.secureZero(u8, buf);
        ctx.allocator.free(buf);
    }
    return try Value.String.create(ctx.allocator, buf[0..key_size]);
}

// php_openssl_get_evp_pkey_type
fn getEvpPkeyType(key_type: c_int) c_int {
    return switch (key_type) {
        OPENSSL_KEYTYPE_RSA => c.EVP_PKEY_RSA,
        OPENSSL_KEYTYPE_DSA => c.EVP_PKEY_DSA,
        OPENSSL_KEYTYPE_DH => c.EVP_PKEY_DH,
        OPENSSL_KEYTYPE_EC => c.EVP_PKEY_EC,
        OPENSSL_KEYTYPE_X25519 => c.EVP_PKEY_X25519,
        OPENSSL_KEYTYPE_ED25519 => c.EVP_PKEY_ED25519,
        OPENSSL_KEYTYPE_X448 => c.EVP_PKEY_X448,
        OPENSSL_KEYTYPE_ED448 => c.EVP_PKEY_ED448,
        else => -1,
    };
}

// php_openssl_get_evp_pkey_name
fn getEvpPkeyName(key_type: c_int) [*:0]const u8 {
    return switch (key_type) {
        OPENSSL_KEYTYPE_RSA => "RSA",
        OPENSSL_KEYTYPE_DSA => "DSA",
        OPENSSL_KEYTYPE_DH => "DH",
        OPENSSL_KEYTYPE_EC => "EC",
        OPENSSL_KEYTYPE_X25519 => "X25519",
        OPENSSL_KEYTYPE_ED25519 => "ED25519",
        OPENSSL_KEYTYPE_X448 => "X448",
        OPENSSL_KEYTYPE_ED448 => "ED448",
        else => "",
    };
}

// php_openssl_generate_private_key: a new key of the configured type,
// also left in req.priv_key
pub fn generatePrivateKey(ctx: *NativeContext, req: *X509Request) RuntimeError!?*c.EVP_PKEY {
    if ((req.priv_key_type == OPENSSL_KEYTYPE_RSA or req.priv_key_type == OPENSSL_KEYTYPE_DH or req.priv_key_type == OPENSSL_KEYTYPE_DSA) and
        req.priv_key_bits < MIN_KEY_LENGTH)
    {
        try warn(ctx, "Private key length must be at least {d} bits, configured to {d}", .{ MIN_KEY_LENGTH, req.priv_key_bits });
        return null;
    }
    const key_type = getEvpPkeyType(req.priv_key_type);
    if (key_type < 0) {
        try warn(ctx, "Unsupported private key type", .{});
        return null;
    }
    const name = getEvpPkeyName(req.priv_key_type);

    const randfile = confGetString(req.req_config, req.section_name, "RANDFILE");
    var seeded = false;
    try loadRandFile(ctx, randfile, &seeded);

    var key: ?*c.EVP_PKEY = null;
    var params: ?*c.EVP_PKEY = null;
    var pctx = v3.pkeyNewFromName(name, key_type);
    defer {
        writeRandFile(ctx, randfile, seeded) catch {};
        c.EVP_PKEY_free(params);
        c.EVP_PKEY_CTX_free(pctx);
    }
    const ok = blk: {
        if (pctx == null) break :blk false;
        if (key_type != c.EVP_PKEY_RSA) {
            if (c.EVP_PKEY_paramgen_init(pctx) <= 0) break :blk false;
            switch (key_type) {
                c.EVP_PKEY_DSA => if (c.EVP_PKEY_CTX_set_dsa_paramgen_bits(pctx, req.priv_key_bits) <= 0) break :blk false,
                c.EVP_PKEY_DH => if (c.EVP_PKEY_CTX_set_dh_paramgen_prime_len(pctx, req.priv_key_bits) <= 0) break :blk false,
                c.EVP_PKEY_EC => {
                    if (req.curve_name == c.NID_undef) {
                        try warn(ctx, "Missing configuration value: \"curve_name\" not set", .{});
                        return null;
                    }
                    if (c.EVP_PKEY_CTX_set_ec_paramgen_curve_nid(pctx, req.curve_name) <= 0 or
                        c.EVP_PKEY_CTX_set_ec_param_enc(pctx, c.OPENSSL_EC_NAMED_CURVE) <= 0) break :blk false;
                },
                else => {},
            }
            if (c.EVP_PKEY_paramgen(pctx, &params) <= 0) break :blk false;
            c.EVP_PKEY_CTX_free(pctx);
            pctx = v3.pkeyNewFromPkey(params.?);
            if (pctx == null) break :blk false;
        }
        if (c.EVP_PKEY_keygen_init(pctx) <= 0) break :blk false;
        if (key_type == c.EVP_PKEY_RSA and c.EVP_PKEY_CTX_set_rsa_keygen_bits(pctx, req.priv_key_bits) <= 0) break :blk false;
        if (c.EVP_PKEY_keygen(pctx, &key) <= 0) break :blk false;
        break :blk true;
    };
    if (!ok) {
        storeErrors(ctx.vm);
        return null;
    }
    req.priv_key = key;
    return key;
}

// php_openssl_add_bn_to_array
pub fn addBnToArray(ctx: *NativeContext, ary: *PhpArray, bn: ?*const c.BIGNUM, name: []const u8) RuntimeError!void {
    const b = bn orelse return;
    const len: usize = @intCast(@divTrunc(c.BN_num_bits(b) + 7, 8));
    const buf = try ctx.allocator.alloc(u8, len);
    defer ctx.allocator.free(buf);
    _ = c.BN_bn2bin(b, buf.ptr);
    try ary.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed(name) }, buf);
}

// php_openssl_dh_pub_from_priv: g^priv mod p, in constant time
pub fn dhPubFromPriv(ctx: *NativeContext, priv_key: *c.BIGNUM, g: *c.BIGNUM, p: *c.BIGNUM) ?*c.BIGNUM {
    const pub_key = c.BN_new() orelse {
        storeErrors(ctx.vm);
        return null;
    };
    const priv_const_time = c.BN_new() orelse {
        c.BN_free(pub_key);
        storeErrors(ctx.vm);
        return null;
    };
    defer c.BN_free(priv_const_time);
    const bctx = c.BN_CTX_new() orelse {
        c.BN_free(pub_key);
        storeErrors(ctx.vm);
        return null;
    };
    defer c.BN_CTX_free(bctx);
    c.BN_with_flags(priv_const_time, priv_key, c.BN_FLG_CONSTTIME);
    if (c.BN_mod_exp_mont(pub_key, g, priv_const_time, p, bctx, null) == 0) {
        c.BN_free(pub_key);
        storeErrors(ctx.vm);
        return null;
    }
    return pub_key;
}

// PHP_OPENSSL_BIO_MODE_R/W: windows opens a binary-flagged file in binary
// mode, so no crlf translation happens on either side
pub fn bioModeR(flags: c_long) [*:0]const u8 {
    if (comptime @import("builtin").os.tag == .windows) return if (flags & c.PKCS7_BINARY != 0) "rb" else "r";
    return "r";
}

pub fn bioModeW(flags: c_long) [*:0]const u8 {
    if (comptime @import("builtin").os.tag == .windows) return if (flags & c.PKCS7_BINARY != 0) "wb" else "w";
    return "w";
}

// php_openssl_bio_new_file
pub fn bioNewFile(ctx: *NativeContext, filename: []const u8, arg_num: usize, mode: [*:0]const u8) RuntimeError!?*c.BIO {
    var path_buf: openssl.PathBuf = undefined;
    const path = try openssl.checkPath(ctx, filename, &path_buf, arg_num) orelse return null;
    const bio = c.BIO_new_file(path.ptr, mode) orelse {
        storeErrors(ctx.vm);
        return null;
    };
    return bio;
}

// ---------------------------------------------------------------- digest names

const MethodList = struct { ctx: *NativeContext, arr: *PhpArray, aliases: bool, failed: bool = false };

// php_openssl_add_method_or_alias / php_openssl_add_method
fn addMethod(name: ?*const c.OBJ_NAME, arg: ?*anyopaque) callconv(.c) void {
    const list: *MethodList = @ptrCast(@alignCast(arg.?));
    const n = name orelse return;
    if (!list.aliases and n.alias != 0) return;
    list.arr.appendCopiedString(list.ctx.allocator, std.mem.span(n.name)) catch {
        list.failed = true;
    };
}

// php_openssl_get_md_methods
pub fn getMdMethods(ctx: *NativeContext, aliases: bool) RuntimeError!*PhpArray {
    _ = openssl.libctx();
    const arr = try ctx.createArray();
    var list = MethodList{ .ctx = ctx, .arr = arr, .aliases = aliases };
    c.OBJ_NAME_do_all_sorted(c.OBJ_NAME_TYPE_MD_METH, addMethod, &list);
    if (list.failed) return error.OutOfMemory;
    return arr;
}

// ---------------------------------------------------------------- symmetric ciphers

// struct php_openssl_cipher_mode
pub const CipherMode = struct {
    is_aead: bool = false,
    is_single_run_aead: bool = false,
    set_tag_length_always: bool = false,
    set_tag_length_when_encrypting: bool = false,
    aad_supports_vector: bool = false,
    aead_get_tag_flag: c_int = 0,
    aead_set_tag_flag: c_int = 0,
    aead_ivlen_flag: c_int = 0,

    // php_openssl_set_aead_flags
    fn setAeadFlags(mode: *CipherMode) void {
        mode.is_aead = true;
        mode.aead_get_tag_flag = c.EVP_CTRL_AEAD_GET_TAG;
        mode.aead_set_tag_flag = c.EVP_CTRL_AEAD_SET_TAG;
        mode.aead_ivlen_flag = c.EVP_CTRL_AEAD_SET_IVLEN;
    }
};

// php_openssl_load_cipher_mode
pub fn loadCipherMode(cipher_type: *const c.EVP_CIPHER) CipherMode {
    const cipher_mode = c.EVP_CIPHER_get_mode(cipher_type);
    var mode = CipherMode{};
    switch (cipher_mode) {
        c.EVP_CIPH_GCM_MODE, c.EVP_CIPH_CCM_MODE, c.EVP_CIPH_SIV_MODE, c.EVP_CIPH_OCB_MODE => {
            // ocb takes the tag length even when decrypting
            // (openssl/openssl#8331)
            mode.set_tag_length_always = cipher_mode == c.EVP_CIPH_OCB_MODE;
            mode.setAeadFlags();
            mode.set_tag_length_when_encrypting = cipher_mode == c.EVP_CIPH_CCM_MODE;
            mode.is_single_run_aead = cipher_mode == c.EVP_CIPH_CCM_MODE;
            mode.aad_supports_vector = cipher_mode == c.EVP_CIPH_SIV_MODE;
        },
        else => if (c.EVP_CIPHER_get_nid(cipher_type) == c.NID_chacha20_poly1305) mode.setAeadFlags(),
    }
    return mode;
}

// the iv or key php hands openssl: the caller's bytes or a copy it frees
const Buf = struct {
    bytes: []const u8,
    owned: ?[]u8 = null,

    fn free(self: *Buf, a: std.mem.Allocator, wipe: bool) void {
        if (self.owned) |o| {
            if (wipe) std.crypto.secureZero(u8, o);
            a.free(o);
            self.owned = null;
        }
    }
};

// php_openssl_validate_iv: an iv of the length the cipher wants, padded
// with NUL bytes or cut, warning as php does
fn validateIv(ctx: *NativeContext, iv: *Buf, iv_required_len: usize, cipher_ctx: *c.EVP_CIPHER_CTX, mode: *const CipherMode) RuntimeError!bool {
    if (mode.is_aead) {
        if (c.EVP_CIPHER_CTX_ctrl(cipher_ctx, mode.aead_ivlen_flag, @truncate(@as(i64, @intCast(iv.bytes.len))), null) <= 0) {
            try warn(ctx, "Setting of IV length for AEAD mode failed", .{});
            return false;
        }
        return true;
    }
    // best case scenario, user behaved
    if (iv.bytes.len == iv_required_len) return true;
    const iv_new = try ctx.allocator.alloc(u8, iv_required_len + 1);
    @memset(iv_new, 0);
    if (iv.bytes.len == 0) {
        // bc behavior
    } else if (iv.bytes.len < iv_required_len) {
        try warn(ctx, "IV passed is only {d} bytes long, cipher expects an IV of precisely {d} bytes, padding with \\0", .{ iv.bytes.len, iv_required_len });
        @memcpy(iv_new[0..iv.bytes.len], iv.bytes);
    } else {
        try warn(ctx, "IV passed is {d} bytes long which is longer than the {d} expected by selected cipher, truncating", .{ iv.bytes.len, iv_required_len });
        @memcpy(iv_new[0..iv_required_len], iv.bytes[0..iv_required_len]);
    }
    iv.owned = iv_new;
    iv.bytes = iv_new[0..iv_required_len];
    return true;
}

// php_openssl_cipher_init
fn cipherInit(
    ctx: *NativeContext,
    cipher_type: *const c.EVP_CIPHER,
    cipher_ctx: *c.EVP_CIPHER_CTX,
    mode: *const CipherMode,
    password: *Buf,
    iv: *Buf,
    tag: ?[]const u8,
    tag_len: c_int,
    options: i64,
    enc: bool,
) RuntimeError!bool {
    const max_iv_len: usize = @intCast(c.EVP_CIPHER_get_iv_length(cipher_type));
    if (enc and iv.bytes.len == 0 and max_iv_len > 0 and !mode.is_aead) {
        try warn(ctx, "Using an empty Initialization Vector (iv) is potentially insecure and not recommended", .{});
    }
    if (c.EVP_CipherInit_ex(cipher_ctx, cipher_type, null, null, null, @intFromBool(enc)) == 0) {
        storeErrors(ctx.vm);
        return false;
    }
    if (!try validateIv(ctx, iv, max_iv_len, cipher_ctx, mode)) return false;
    if (mode.set_tag_length_always or (enc and mode.set_tag_length_when_encrypting)) {
        if (c.EVP_CIPHER_CTX_ctrl(cipher_ctx, mode.aead_set_tag_flag, tag_len, null) <= 0) {
            try warn(ctx, "Setting tag length for AEAD cipher failed", .{});
            return false;
        }
    }
    if (!enc) if (tag) |t| if (tag_len > 0) {
        if (!mode.is_aead) {
            try warn(ctx, "The tag cannot be used because the cipher algorithm does not support AEAD", .{});
        } else if (c.EVP_CIPHER_CTX_ctrl(cipher_ctx, mode.aead_set_tag_flag, tag_len, @constCast(t.ptr)) <= 0) {
            try warn(ctx, "Setting tag for AEAD cipher decryption failed", .{});
            return false;
        }
    };
    // check and set key
    const password_len: c_int = @intCast(password.bytes.len);
    const key_len = c.EVP_CIPHER_get_key_length(cipher_type);
    var key: [*c]const u8 = password.bytes.ptr;
    if (key_len > password_len) {
        if ((options & openssl.OPENSSL_DONT_ZERO_PAD_KEY) != 0 and c.EVP_CIPHER_CTX_set_key_length(cipher_ctx, password_len) == 0) {
            storeErrors(ctx.vm);
            try warn(ctx, "Key length cannot be set for the cipher algorithm", .{});
            return false;
        }
        const padded = try ctx.allocator.alloc(u8, @intCast(key_len));
        @memset(padded, 0);
        @memcpy(padded[0..password.bytes.len], password.bytes);
        password.owned = padded;
        password.bytes = padded;
        key = padded.ptr;
    } else if (password_len > key_len and c.EVP_CIPHER_CTX_set_key_length(cipher_ctx, password_len) == 0) {
        storeErrors(ctx.vm);
    }
    if (c.EVP_CipherInit_ex(cipher_ctx, null, null, key, iv.bytes.ptr, @intFromBool(enc)) == 0) {
        storeErrors(ctx.vm);
        return false;
    }
    if ((options & openssl.OPENSSL_ZERO_PADDING) != 0) _ = c.EVP_CIPHER_CTX_set_padding(cipher_ctx, 0);
    return true;
}

// php_openssl_cipher_update: the output buffer (sized for the final block
// too) and how much of it the update filled
fn cipherUpdate(
    ctx: *NativeContext,
    cipher_type: *const c.EVP_CIPHER,
    cipher_ctx: *c.EVP_CIPHER_CTX,
    mode: *const CipherMode,
    outlen: *c_int,
    data: []const u8,
    aad_in: ?[]const u8,
) RuntimeError!?[]u8 {
    var i: c_int = 0;
    const block_size: usize = @intCast(c.EVP_CIPHER_get_block_size(cipher_type));
    var size = data.len + block_size;
    // aead modes without vector aad read null as no aad at all
    const aad: ?[]const u8 = if (!mode.aad_supports_vector and aad_in == null) "" else aad_in;
    if (mode.is_single_run_aead and c.EVP_CipherUpdate(cipher_ctx, null, &i, null, @intCast(data.len)) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Setting of data length failed", .{});
        return null;
    }
    // null means zero aad items, "" one empty item
    if (mode.is_aead) if (aad) |ad| if (c.EVP_CipherUpdate(cipher_ctx, null, &i, ad.ptr, @intCast(ad.len)) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Setting of additional application data failed", .{});
        return null;
    };
    // rfc 5649 wrap-with-padding may write one more block
    if (c.EVP_CIPHER_get_mode(cipher_type) == c.EVP_CIPH_WRAP_MODE) size += block_size;
    const out = try ctx.allocator.alloc(u8, size);
    if (c.EVP_CipherUpdate(cipher_ctx, out.ptr, &i, data.ptr, @intCast(data.len)) == 0) {
        storeErrors(ctx.vm);
        ctx.allocator.free(out);
        return null;
    }
    outlen.* = i;
    return out;
}

// php_openssl_encrypt: the ciphertext, base64 unless OPENSSL_RAW_DATA; the
// tag goes to argument #6 when the caller passed it
pub fn encrypt(
    ctx: *NativeContext,
    data: []const u8,
    method: [:0]const u8,
    password_in: []const u8,
    options: i64,
    iv_in: []const u8,
    tag_args: ?[]const Value,
    tag_len_in: i64,
    aad: ?[]const u8,
) RuntimeError!?Value.String {
    if (try openssl.exceedsInt(ctx, data.len > std.math.maxInt(c_int), "data")) return error.RuntimeError;
    if (try openssl.exceedsInt(ctx, password_in.len > std.math.maxInt(c_int), "password")) return error.RuntimeError;
    if (try openssl.exceedsInt(ctx, aad != null and aad.?.len > std.math.maxInt(c_int), "aad")) return error.RuntimeError;
    if (try openssl.exceedsInt(ctx, tag_len_in > std.math.maxInt(c_int) or tag_len_in < std.math.minInt(c_int), "tag_len")) return error.RuntimeError;
    const tag_len: c_int = @intCast(tag_len_in);

    const cipher_type = v3.getEvpCipherByName(method) orelse {
        try warn(ctx, "Unknown cipher algorithm", .{});
        return null;
    };
    defer v3.releaseEvpCipher(cipher_type);
    const cipher_ctx = c.EVP_CIPHER_CTX_new() orelse {
        try warn(ctx, "Failed to create cipher context", .{});
        return null;
    };
    defer {
        _ = c.EVP_CIPHER_CTX_reset(cipher_ctx);
        c.EVP_CIPHER_CTX_free(cipher_ctx);
    }
    const mode = loadCipherMode(cipher_type);
    const a = ctx.allocator;
    var password = Buf{ .bytes = password_in };
    defer password.free(a, true);
    var iv = Buf{ .bytes = iv_in };
    defer iv.free(a, false);

    var outlen: c_int = 0;
    if (!try cipherInit(ctx, cipher_type, cipher_ctx, &mode, &password, &iv, null, tag_len, options, true)) return null;
    const outbuf = try cipherUpdate(ctx, cipher_type, cipher_ctx, &mode, &outlen, data, aad) orelse return null;
    defer a.free(outbuf);
    var i: c_int = 0;
    if (c.EVP_EncryptFinal(cipher_ctx, outbuf.ptr + @as(usize, @intCast(outlen)), &i) == 0) {
        storeErrors(ctx.vm);
        return null;
    }
    outlen += i;
    const raw = outbuf[0..@intCast(outlen)];
    const result = if ((options & openssl.OPENSSL_RAW_DATA) != 0)
        try Value.String.create(a, raw)
    else blk: {
        const encoded = try strings.base64Encode(a, raw);
        if (encoded.len > 0) break :blk try Value.String.adopt(a, encoded);
        a.free(encoded);
        break :blk try Value.String.create(a, "");
    };
    if (mode.is_aead and tag_args != null) {
        // a tag_len the cipher refuses fails below, before any use of it
        const tag_buf = try a.alloc(u8, @intCast(@max(tag_len, 0)));
        defer a.free(tag_buf);
        if (c.EVP_CIPHER_CTX_ctrl(cipher_ctx, mode.aead_get_tag_flag, tag_len, tag_buf.ptr) > 0) {
            const tag_str = try Value.String.create(a, tag_buf);
            defer tag_str.release();
            ctx.setCallerVar(5, tag_args.?.len, .{ .string = tag_str });
        } else {
            try warn(ctx, "Retrieving verification tag failed", .{});
            result.release();
            return null;
        }
    } else if (tag_args) |args| {
        ctx.setCallerVar(5, args.len, .null);
    } else if (mode.is_aead) {
        try warn(ctx, "A tag should be provided when using AEAD mode", .{});
        result.release();
        return null;
    }
    return result;
}

// php_openssl_decrypt
pub fn decrypt(
    ctx: *NativeContext,
    data_in: []const u8,
    method: [:0]const u8,
    password_in: []const u8,
    options: i64,
    iv_in: []const u8,
    tag: ?[]const u8,
    aad: ?[]const u8,
) RuntimeError!?Value.String {
    const tag_len_full: usize = if (tag) |t| t.len else 0;
    if (try openssl.exceedsInt(ctx, data_in.len > std.math.maxInt(c_int), "data")) return error.RuntimeError;
    if (try openssl.exceedsInt(ctx, password_in.len > std.math.maxInt(c_int), "password")) return error.RuntimeError;
    if (try openssl.exceedsInt(ctx, aad != null and aad.?.len > std.math.maxInt(c_int), "aad")) return error.RuntimeError;
    if (try openssl.exceedsInt(ctx, tag_len_full > std.math.maxInt(c_int), "tag")) return error.RuntimeError;
    const tag_len: c_int = @intCast(tag_len_full);

    const cipher_type = v3.getEvpCipherByName(method) orelse {
        try warn(ctx, "Unknown cipher algorithm", .{});
        return null;
    };
    defer v3.releaseEvpCipher(cipher_type);
    const cipher_ctx = c.EVP_CIPHER_CTX_new() orelse {
        try warn(ctx, "Failed to create cipher context", .{});
        return null;
    };
    defer {
        _ = c.EVP_CIPHER_CTX_reset(cipher_ctx);
        c.EVP_CIPHER_CTX_free(cipher_ctx);
    }
    const mode = loadCipherMode(cipher_type);
    const a = ctx.allocator;
    var data = data_in;
    var decoded: ?[]u8 = null;
    defer if (decoded) |d| a.free(d);
    if ((options & openssl.OPENSSL_RAW_DATA) == 0) {
        decoded = try strings.base64DecodeLoose(a, data_in);
        data = decoded.?;
    }
    var password = Buf{ .bytes = password_in };
    defer password.free(a, true);
    var iv = Buf{ .bytes = iv_in };
    defer iv.free(a, false);

    var outlen: c_int = 0;
    if (!try cipherInit(ctx, cipher_type, cipher_ctx, &mode, &password, &iv, tag, tag_len, options, false)) return null;
    const outbuf = try cipherUpdate(ctx, cipher_type, cipher_ctx, &mode, &outlen, data, aad) orelse return null;
    defer {
        std.crypto.secureZero(u8, outbuf);
        a.free(outbuf);
    }
    var i: c_int = 0;
    if (!mode.is_single_run_aead and c.EVP_DecryptFinal(cipher_ctx, outbuf.ptr + @as(usize, @intCast(outlen)), &i) == 0) {
        storeErrors(ctx.vm);
        return null;
    }
    outlen += i;
    return try Value.String.create(a, outbuf[0..@intCast(outlen)]);
}

// php_openssl_get_evp_cipher_by_name_with_warning
pub fn getEvpCipherByNameWithWarning(ctx: *NativeContext, method: [:0]const u8) RuntimeError!?*const c.EVP_CIPHER {
    return v3.getEvpCipherByName(method) orelse {
        try warn(ctx, "Unknown cipher algorithm", .{});
        return null;
    };
}

// php_openssl_random_pseudo_bytes
pub fn randomPseudoBytes(ctx: *NativeContext, buffer_length: i64) RuntimeError!Value.String {
    if (buffer_length <= 0) return openssl.argumentValueError(ctx, 1, "must be greater than 0", .{});
    if (buffer_length > std.math.maxInt(c_int)) return openssl.argumentValueError(ctx, 1, "must be less than or equal to {d}", .{std.math.maxInt(c_int)});
    const buf = try ctx.allocator.alloc(u8, @intCast(buffer_length));
    if (c.RAND_bytes(buf.ptr, @intCast(buffer_length)) <= 0) {
        ctx.allocator.free(buf);
        storeErrors(ctx.vm);
        try ctx.vm.setPendingException("Exception", "Error reading from source device");
        return error.RuntimeError;
    }
    return Value.String.adopt(ctx.allocator, buf);
}
