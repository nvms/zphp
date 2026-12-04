const std = @import("std");

// natives whose first parameter is by reference: the caller's array is passed
// in place and the native mutates it. the compiler separates a shared array
// before the call, and the VM treats the native's hold on it as an alias of
// the reference set rather than a value copy
const arg0_by_ref = [_][]const u8{
    "sort",         "rsort",      "asort",                "arsort",          "ksort",      "krsort",    "natsort",     "natcasesort",
    "usort",        "uasort",     "uksort",               "shuffle",         "array_push", "array_pop", "array_shift", "array_unshift",
    "array_splice", "array_walk", "array_walk_recursive", "array_multisort", "end",        "reset",     "next",        "prev",
    "each",         "extract",
};

// an unqualified builtin call inside a namespace resolves to the namespaced
// name at compile time (e.g. Foo\Bar\array_shift) but falls back to the
// global native at runtime, so match on the basename
pub fn arg0IsByRef(name: []const u8) bool {
    const base = if (std.mem.lastIndexOfScalar(u8, name, '\\')) |i| name[i + 1 ..] else name;
    for (arg0_by_ref) |candidate| if (std.ascii.eqlIgnoreCase(candidate, base)) return true;
    return false;
}

// All output positions implemented by the native library. Check these before
// entering native code: setCallerVar is too late for callbacks and in-place
// mutations (and cannot return a binding error).
pub fn isByRef(name: []const u8, index: usize) bool {
    const base = if (std.mem.lastIndexOfScalar(u8, name, '\\')) |i| name[i + 1 ..] else name;
    if (index == 0 and arg0IsByRef(base)) return true;
    const Output = struct { name: []const u8, index: usize };
    const outputs = [_]Output{
        .{ .name = "pcntl_wait", .index = 0 },
        .{ .name = "settype", .index = 0 },
        .{ .name = "parse_str", .index = 1 },
        .{ .name = "gmp_prevprime", .index = 1 },
        .{ .name = "mb_parse_str", .index = 1 },
        .{ .name = "system", .index = 1 },
        .{ .name = "passthru", .index = 1 },
        .{ .name = "exec", .index = 1 },
        .{ .name = "pcntl_waitpid", .index = 1 },
        .{ .name = "curl_multi_exec", .index = 1 },
        .{ .name = "curl_multi_info_read", .index = 1 },
        .{ .name = "openssl_random_pseudo_bytes", .index = 1 },
        .{ .name = "openssl_pkey_export", .index = 1 },
        .{ .name = "openssl_sign", .index = 1 },
        .{ .name = "openssl_private_encrypt", .index = 1 },
        .{ .name = "openssl_private_decrypt", .index = 1 },
        .{ .name = "openssl_public_encrypt", .index = 1 },
        .{ .name = "openssl_public_decrypt", .index = 1 },
        .{ .name = "openssl_seal", .index = 1 },
        .{ .name = "openssl_seal", .index = 2 },
        .{ .name = "openssl_seal", .index = 5 },
        .{ .name = "openssl_open", .index = 1 },
        .{ .name = "openssl_x509_export", .index = 1 },
        .{ .name = "openssl_pkcs12_export", .index = 1 },
        .{ .name = "openssl_pkcs12_read", .index = 1 },
        .{ .name = "openssl_csr_export", .index = 1 },
        .{ .name = "openssl_csr_new", .index = 1 },
        .{ .name = "openssl_pkcs7_read", .index = 1 },
        .{ .name = "openssl_cms_read", .index = 1 },
        .{ .name = "preg_match", .index = 2 },
        .{ .name = "preg_match_all", .index = 2 },
        .{ .name = "similar_text", .index = 2 },
        .{ .name = "is_callable", .index = 2 },
        .{ .name = "getopt", .index = 2 },
        .{ .name = "exec", .index = 2 },
        .{ .name = "proc_open", .index = 2 },
        .{ .name = "pcntl_sigprocmask", .index = 2 },
        .{ .name = "ldap_get_option", .index = 2 },
        .{ .name = "xml_parse_into_struct", .index = 2 },
        .{ .name = "xml_parse_into_struct", .index = 3 },
        .{ .name = "str_replace", .index = 3 },
        .{ .name = "str_ireplace", .index = 3 },
        .{ .name = "preg_replace_callback_array", .index = 3 },
        .{ .name = "preg_replace", .index = 4 },
        .{ .name = "preg_filter", .index = 4 },
        .{ .name = "preg_replace_callback", .index = 4 },
        .{ .name = "openssl_encrypt", .index = 5 },
        .{ .name = "stream_socket_client", .index = 1 },
        .{ .name = "stream_socket_client", .index = 2 },
        .{ .name = "stream_socket_server", .index = 1 },
        .{ .name = "stream_socket_server", .index = 2 },
        .{ .name = "stream_socket_accept", .index = 2 },
        .{ .name = "stream_socket_recvfrom", .index = 3 },
        .{ .name = "fsockopen", .index = 2 },
        .{ .name = "fsockopen", .index = 3 },
        .{ .name = "pfsockopen", .index = 2 },
        .{ .name = "pfsockopen", .index = 3 },
        .{ .name = "flock", .index = 2 },
        .{ .name = "SplFileObject::flock", .index = 1 },
        .{ .name = "PDOStatement::bindParam", .index = 1 },
        .{ .name = "PDOStatement::bindColumn", .index = 1 },
        .{ .name = "Url::parse", .index = 2 },
        .{ .name = "Url::__construct", .index = 2 },
        .{ .name = "Url::resolve", .index = 1 },
        .{ .name = "UrlBuilder::build", .index = 1 },
        .{ .name = "intltz_get_offset", .index = 3 },
        .{ .name = "intltz_get_offset", .index = 4 },
        .{ .name = "IntlTimeZone::getOffset", .index = 2 },
        .{ .name = "IntlTimeZone::getOffset", .index = 3 },
        .{ .name = "intltz_get_canonical_id", .index = 1 },
        .{ .name = "IntlTimeZone::getCanonicalID", .index = 1 },
        .{ .name = "datefmt_parse", .index = 2 },
        .{ .name = "datefmt_localtime", .index = 2 },
        .{ .name = "IntlDateFormatter::parse", .index = 1 },
        .{ .name = "IntlDateFormatter::localtime", .index = 1 },
        .{ .name = "IntlDateFormatter::parseToCalendar", .index = 1 },
        .{ .name = "collator_sort", .index = 1 },
        .{ .name = "collator_asort", .index = 1 },
        .{ .name = "collator_sort_with_sort_keys", .index = 1 },
        .{ .name = "Collator::sort", .index = 0 },
        .{ .name = "Collator::asort", .index = 0 },
        .{ .name = "Collator::sortWithSortKeys", .index = 0 },
        .{ .name = "numfmt_parse", .index = 3 },
        .{ .name = "numfmt_parse_currency", .index = 2 },
        .{ .name = "numfmt_parse_currency", .index = 3 },
        .{ .name = "NumberFormatter::parse", .index = 2 },
        .{ .name = "NumberFormatter::parseCurrency", .index = 1 },
        .{ .name = "NumberFormatter::parseCurrency", .index = 2 },
        .{ .name = "grapheme_extract", .index = 4 },
        .{ .name = "UConverter::toUCallback", .index = 3 },
        .{ .name = "UConverter::fromUCallback", .index = 3 },
        .{ .name = "Spoofchecker::isSuspicious", .index = 1 },
        .{ .name = "Spoofchecker::areConfusable", .index = 2 },
        .{ .name = "Spoofchecker::areBidiConfusable", .index = 3 },
        .{ .name = "idn_to_ascii", .index = 3 },
        .{ .name = "idn_to_utf8", .index = 3 },
        .{ .name = "getmxrr", .index = 1 },
        .{ .name = "getmxrr", .index = 2 },
        .{ .name = "dns_get_mx", .index = 1 },
        .{ .name = "dns_get_mx", .index = 2 },
        .{ .name = "dns_get_record", .index = 2 },
        .{ .name = "dns_get_record", .index = 3 },
        .{ .name = "getimagesize", .index = 1 },
        .{ .name = "getimagesizefromstring", .index = 1 },
        .{ .name = "headers_sent", .index = 0 },
        .{ .name = "headers_sent", .index = 1 },
    };
    for (outputs) |output| {
        if (index == output.index and std.ascii.eqlIgnoreCase(base, output.name)) return true;
    }
    if (std.ascii.eqlIgnoreCase(base, "stream_select")) return index < 3;
    if (std.ascii.eqlIgnoreCase(base, "array_multisort")) return true;
    if (std.ascii.eqlIgnoreCase(base, "sscanf") or std.ascii.eqlIgnoreCase(base, "fscanf") or std.ascii.eqlIgnoreCase(base, "mb_convert_variables")) return index >= 2;
    if (std.ascii.eqlIgnoreCase(base, "SplFileObject::fscanf")) return index >= 1;
    return false;
}

// every native with at least one output position, lowercase. the argument
// guard consults this on every cold call site, so it is a keyed lookup rather
// than a walk over the position tables above
const by_ref_names = std.StaticStringMap(void).initComptime(.{
    .{"sort"},                            .{"rsort"},                   .{"asort"},                        .{"arsort"},                       .{"ksort"},
    .{"krsort"},                          .{"natsort"},                 .{"natcasesort"},                  .{"usort"},                        .{"uasort"},
    .{"uksort"},                          .{"shuffle"},                 .{"array_push"},                   .{"array_pop"},                    .{"array_shift"},
    .{"array_unshift"},                   .{"array_splice"},            .{"array_walk"},                   .{"array_walk_recursive"},         .{"array_multisort"},
    .{"end"},                             .{"reset"},                   .{"next"},                         .{"prev"},                         .{"each"},
    .{"extract"},                         .{"pcntl_wait"},              .{"parse_str"},                    .{"system"},                       .{"passthru"},
    .{"exec"},                            .{"pcntl_waitpid"},           .{"curl_multi_exec"},              .{"curl_multi_info_read"},         .{"openssl_random_pseudo_bytes"},
    .{"preg_match"},                      .{"preg_match_all"},          .{"similar_text"},                 .{"is_callable"},                  .{"getopt"},
    .{"proc_open"},                       .{"pcntl_sigprocmask"},       .{"ldap_get_option"},              .{"str_replace"},                  .{"str_ireplace"},
    .{"preg_replace_callback_array"},     .{"preg_replace"},            .{"preg_filter"},                  .{"preg_replace_callback"},        .{"openssl_encrypt"},
    .{"openssl_pkey_export"},             .{"openssl_sign"},            .{"openssl_private_encrypt"},      .{"openssl_private_decrypt"},      .{"openssl_public_encrypt"},
    .{"openssl_public_decrypt"},          .{"openssl_seal"},            .{"openssl_open"},                 .{"stream_select"},                .{"sscanf"},
    .{"fscanf"},                          .{"mb_convert_variables"},    .{"mb_parse_str"},                 .{"stream_socket_client"},         .{"stream_socket_server"},
    .{"stream_socket_accept"},            .{"fsockopen"},               .{"pfsockopen"},                   .{"flock"},                        .{"splfileobject::fscanf"},
    .{"splfileobject::flock"},            .{"getmxrr"},                 .{"dns_get_mx"},                   .{"dns_get_record"},               .{"getimagesize"},
    .{"getimagesizefromstring"},          .{"stream_socket_recvfrom"},  .{"settype"},                      .{"headers_sent"},                 .{"gmp_prevprime"},
    .{"url::parse"},                      .{"url::__construct"},        .{"url::resolve"},                 .{"urlbuilder::build"},            .{"pdostatement::bindparam"},
    .{"pdostatement::bindcolumn"},        .{"intltz_get_offset"},       .{"intltimezone::getoffset"},      .{"intltz_get_canonical_id"},      .{"intltimezone::getcanonicalid"},
    .{"datefmt_parse"},                   .{"datefmt_localtime"},       .{"intldateformatter::parse"},     .{"intldateformatter::localtime"}, .{"intldateformatter::parsetocalendar"},
    .{"collator_sort"},                   .{"collator_asort"},          .{"collator_sort_with_sort_keys"}, .{"collator::sort"},               .{"collator::asort"},
    .{"collator::sortwithsortkeys"},      .{"numfmt_parse"},            .{"numfmt_parse_currency"},        .{"numberformatter::parse"},       .{"numberformatter::parsecurrency"},
    .{"idn_to_ascii"},                    .{"idn_to_utf8"},             .{"grapheme_extract"},             .{"spoofchecker::issuspicious"},   .{"spoofchecker::areconfusable"},
    .{"spoofchecker::arebidiconfusable"}, .{"uconverter::toucallback"}, .{"uconverter::fromucallback"},    .{"openssl_x509_export"},          .{"openssl_pkcs12_export"},
    .{"openssl_pkcs12_read"},             .{"openssl_csr_export"},      .{"openssl_csr_new"},              .{"openssl_pkcs7_read"},           .{"openssl_cms_read"},
    .{"xml_parse_into_struct"},
});

pub fn hasByRefParams(name: []const u8) bool {
    const base = if (std.mem.lastIndexOfScalar(u8, name, '\\')) |i| name[i + 1 ..] else name;
    var lower: [64]u8 = undefined;
    if (base.len > lower.len) return false;
    for (base, 0..) |c, i| lower[i] = std.ascii.toLower(c);
    return by_ref_names.has(lower[0..base.len]);
}

test "hasByRefParams agrees with the position tables" {
    const names = [_][]const u8{ "sort", "PREG_MATCH", "Vendor\\str_replace", "sscanf", "fscanf", "mb_parse_str", "stream_select", "array_multisort", "openssl_encrypt", "strlen", "count", "App\\array_map" };
    for (names) |name| {
        var expected = false;
        for (0..6) |i| if (isByRef(name, i)) {
            expected = true;
        };
        try std.testing.expectEqual(expected, hasByRefParams(name));
    }
}

test "native output parameter positions" {
    try std.testing.expect(isByRef("preg_match", 2));
    try std.testing.expect(!isByRef("preg_match", 1));
    try std.testing.expect(isByRef("Vendor\\PREG_REPLACE", 4));
    try std.testing.expect(isByRef("preg_replace_callback_array", 3));
    try std.testing.expect(!isByRef("preg_replace_callback_array", 4));
    try std.testing.expect(isByRef("sscanf", 8));
    try std.testing.expect(!isByRef("sscanf", 1));
    try std.testing.expect(isByRef("mb_convert_variables", 3));
    try std.testing.expect(isByRef("mb_parse_str", 1));
    try std.testing.expect(!isByRef("mb_parse_str", 0));
    try std.testing.expect(isByRef("fscanf", 2));
    try std.testing.expect(!isByRef("fscanf", 1));
    try std.testing.expect(isByRef("stream_select", 2));
    try std.testing.expect(!isByRef("stream_select", 3));
    try std.testing.expect(isByRef("SORT", 0));
    try std.testing.expect(!isByRef("strlen", 0));
}
