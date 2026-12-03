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
