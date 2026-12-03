// the ICU entry points the intl port calls: the C ABI of icu_date_shim.cpp
// (ICU's C++ calendar, time zone and date format classes) and the unversioned
// C wrappers of icu_shim.c. libicu renames its symbols per version
// (u_strFromUTF8 -> u_strFromUTF8_78), so nothing here names ICU directly

pub const UChar = u16;
pub const UErrorCode = i32;

pub const U_ZERO_ERROR: UErrorCode = 0;
pub const U_ILLEGAL_ARGUMENT_ERROR: UErrorCode = 1;
pub const U_INTERNAL_PROGRAM_ERROR: UErrorCode = 5;
pub const U_MEMORY_ALLOCATION_ERROR: UErrorCode = 7;
pub const U_INVALID_CHAR_FOUND: UErrorCode = 10;
pub const U_BUFFER_OVERFLOW_ERROR: UErrorCode = 15;
pub const U_UNSUPPORTED_ERROR: UErrorCode = 16;
pub const U_STRING_NOT_TERMINATED_WARNING: UErrorCode = -124;

pub fn failure(code: UErrorCode) bool {
    return code > U_ZERO_ERROR;
}

pub const ULOC_ACTUAL_LOCALE: i32 = 0;
pub const ULOC_VALID_LOCALE: i32 = 1;
// ULOC_FULLNAME_CAPACITY
pub const ULOC_FULLNAME_CAPACITY = 157;

pub const Calendar = opaque {};
pub const TimeZone = opaque {};
pub const UDateFormat = opaque {};
pub const StringEnumeration = opaque {};
pub const DateTimePatternGenerator = opaque {};
pub const UStr = opaque {};

// versions and constants
pub extern fn zphp_icu_version() [*:0]const u8;
pub extern fn zphp_icu_data_version() ?[*:0]const u8;
pub extern fn zphp_icu_version_major() i32;
pub extern fn zphp_ucal_field_count() i32;
pub extern fn zphp_icu_constant_count() i32;
pub extern fn zphp_icu_constant_name(i: i32) [*:0]const u8;
pub extern fn zphp_icu_constant_value(i: i32) i64;
pub extern fn zphp_u_error_name(code: i32) [*:0]const u8;

// strings (icu_shim.c)
pub extern fn zphp_u_strFromUTF8(dest: ?[*]UChar, cap: i32, plen: ?*i32, src: [*]const u8, srcLen: i32, err: *UErrorCode) ?[*]UChar;
pub extern fn zphp_u_strToUTF8(dest: ?[*]u8, cap: i32, plen: ?*i32, src: [*]const UChar, srcLen: i32, err: *UErrorCode) ?[*]u8;
pub extern fn zphp_ustr_free(s: *UStr) void;
pub extern fn zphp_ustr_buffer(s: *const UStr, len: *i32) ?[*]const UChar;
pub extern fn zphp_ustr_is_bogus(s: *const UStr) i32;

// locales
pub extern fn zphp_uloc_getDefault() [*:0]const u8;
pub extern fn zphp_uloc_canonicalize(loc: [*:0]const u8, buf: [*]u8, cap: i32, err: *UErrorCode) i32;
pub extern fn zphp_locale_check(name: [*:0]const u8, bogus: *i32, iso3_len: *i32) void;

// enumerations
pub extern fn zphp_strenum_delete(se: *StringEnumeration) void;
pub extern fn zphp_strenum_count(se: *StringEnumeration, status: *UErrorCode) i32;
pub extern fn zphp_strenum_next(se: *StringEnumeration, len: *i32, status: *UErrorCode) ?[*]const u8;
pub extern fn zphp_strenum_reset(se: *StringEnumeration, status: *UErrorCode) void;

// time zones
pub extern fn zphp_tz_create(id: [*]const UChar, len: i32) ?*TimeZone;
pub extern fn zphp_tz_create_inv(id: [*]const u8, len: i32) ?*TimeZone;
pub extern fn zphp_tz_create_default() ?*TimeZone;
pub extern fn zphp_tz_gmt() ?*TimeZone;
pub extern fn zphp_tz_unknown() ?*TimeZone;
pub extern fn zphp_tz_clone(tz: *const TimeZone) ?*TimeZone;
pub extern fn zphp_tz_delete(tz: *TimeZone) void;
pub extern fn zphp_tz_is_unknown(tz: *const TimeZone) i32;
pub extern fn zphp_tz_equals(a: *const TimeZone, b: *const TimeZone) i32;
pub extern fn zphp_tz_get_id(tz: *const TimeZone) *UStr;
pub extern fn zphp_tz_use_daylight_time(tz: *const TimeZone) i32;
pub extern fn zphp_tz_get_offset(tz: *const TimeZone, date: f64, local: i32, raw: *i32, dst: *i32, status: *UErrorCode) void;
pub extern fn zphp_tz_get_raw_offset(tz: *const TimeZone) i32;
pub extern fn zphp_tz_has_same_rules(a: *const TimeZone, b: *const TimeZone) i32;
pub extern fn zphp_tz_get_dst_savings(tz: *const TimeZone) i32;
pub extern fn zphp_tz_get_display_name(tz: *const TimeZone, daylight: i32, display_type: i32, locale: [*:0]const u8) *UStr;
pub extern fn zphp_tz_count_equivalent_ids(id: [*]const UChar, len: i32) i32;
pub extern fn zphp_tz_get_equivalent_id(id: [*]const UChar, len: i32, index: i32) *UStr;
pub extern fn zphp_tz_get_canonical_id(id: [*]const UChar, len: i32, is_system: *i32, status: *UErrorCode) *UStr;
pub extern fn zphp_tz_get_iana_id(id: [*]const UChar, len: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_tz_get_region(id: [*]const UChar, len: i32, buf: [*]u8, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_tz_get_tz_data_version(status: *UErrorCode) [*:0]const u8;
pub extern fn zphp_tz_get_windows_id(id: [*]const UChar, len: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_tz_get_id_for_windows_id(id: [*]const UChar, len: i32, region: ?[*:0]const u8, status: *UErrorCode) *UStr;
pub extern fn zphp_tz_create_enumeration() ?*StringEnumeration;
pub extern fn zphp_tz_create_enumeration_country(country: [*:0]const u8) ?*StringEnumeration;
pub extern fn zphp_tz_create_enumeration_offset(offset: i32) ?*StringEnumeration;
pub extern fn zphp_tz_create_id_enumeration(zone_type: i32, region: ?[*:0]const u8, offset: ?*const i32, status: *UErrorCode) ?*StringEnumeration;

// calendars
pub extern fn zphp_cal_create_instance(tz: *TimeZone, locale: [*:0]const u8, status: *UErrorCode) ?*Calendar;
pub extern fn zphp_cal_create_for_locale(locale: [*:0]const u8, status: *UErrorCode) ?*Calendar;
pub extern fn zphp_cal_is_gregorian(cal: *const Calendar) i32;
pub extern fn zphp_cal_clone(cal: *const Calendar) ?*Calendar;
pub extern fn zphp_cal_delete(cal: *Calendar) void;
pub extern fn zphp_cal_get_now() f64;
pub extern fn zphp_cal_available_locale_count() i32;
pub extern fn zphp_cal_available_locale(i: i32) [*:0]const u8;
pub extern fn zphp_cal_keyword_values(key: [*:0]const u8, locale: [*:0]const u8, common: i32, status: *UErrorCode) ?*StringEnumeration;
pub extern fn zphp_cal_get(cal: *const Calendar, field: i32, status: *UErrorCode) i32;
pub extern fn zphp_cal_get_actual_maximum(cal: *const Calendar, field: i32, status: *UErrorCode) i32;
pub extern fn zphp_cal_get_actual_minimum(cal: *const Calendar, field: i32, status: *UErrorCode) i32;
pub extern fn zphp_cal_get_greatest_minimum(cal: *const Calendar, field: i32) i32;
pub extern fn zphp_cal_get_least_maximum(cal: *const Calendar, field: i32) i32;
pub extern fn zphp_cal_get_maximum(cal: *const Calendar, field: i32) i32;
pub extern fn zphp_cal_get_minimum(cal: *const Calendar, field: i32) i32;
pub extern fn zphp_cal_get_time(cal: *const Calendar, status: *UErrorCode) f64;
pub extern fn zphp_cal_set_time(cal: *Calendar, t: f64, status: *UErrorCode) void;
pub extern fn zphp_cal_add(cal: *Calendar, field: i32, amount: i32, status: *UErrorCode) void;
pub extern fn zphp_cal_roll(cal: *Calendar, field: i32, amount: i32, status: *UErrorCode) void;
pub extern fn zphp_cal_adopt_time_zone(cal: *Calendar, tz: *TimeZone) void;
pub extern fn zphp_cal_get_time_zone(cal: *const Calendar) ?*TimeZone;
pub extern fn zphp_cal_time_zone_ref(cal: *const Calendar) *const TimeZone;
pub extern fn zphp_cal_after(cal: *const Calendar, when: *const Calendar, status: *UErrorCode) i32;
pub extern fn zphp_cal_before(cal: *const Calendar, when: *const Calendar, status: *UErrorCode) i32;
pub extern fn zphp_cal_equals(cal: *const Calendar, other: *const Calendar, status: *UErrorCode) i32;
pub extern fn zphp_cal_is_equivalent_to(cal: *const Calendar, other: *const Calendar) i32;
pub extern fn zphp_cal_set_field(cal: *Calendar, field: i32, value: i32) void;
pub extern fn zphp_cal_set3(cal: *Calendar, y: i32, m: i32, d: i32) void;
pub extern fn zphp_cal_set5(cal: *Calendar, y: i32, m: i32, d: i32, h: i32, mi: i32) void;
pub extern fn zphp_cal_set6(cal: *Calendar, y: i32, m: i32, d: i32, h: i32, mi: i32, s: i32) void;
pub extern fn zphp_cal_clear(cal: *Calendar) void;
pub extern fn zphp_cal_clear_field(cal: *Calendar, field: i32) void;
pub extern fn zphp_cal_field_difference(cal: *Calendar, when: f64, field: i32, status: *UErrorCode) i32;
pub extern fn zphp_cal_get_day_of_week_type(cal: *const Calendar, dow: i32, status: *UErrorCode) i32;
pub extern fn zphp_cal_get_first_day_of_week(cal: *const Calendar, status: *UErrorCode) i32;
pub extern fn zphp_cal_set_first_day_of_week(cal: *Calendar, dow: i32) void;
pub extern fn zphp_cal_get_minimal_days_in_first_week(cal: *const Calendar) i32;
pub extern fn zphp_cal_set_minimal_days_in_first_week(cal: *Calendar, days: i32) void;
pub extern fn zphp_cal_get_locale(cal: *const Calendar, locale_type: i32, buf: [*]u8, cap: i32, status: *UErrorCode) void;
pub extern fn zphp_cal_get_type(cal: *const Calendar) [*:0]const u8;
pub extern fn zphp_cal_get_weekend_transition(cal: *const Calendar, dow: i32, status: *UErrorCode) i32;
pub extern fn zphp_cal_in_daylight_time(cal: *const Calendar, status: *UErrorCode) i32;
pub extern fn zphp_cal_is_lenient(cal: *const Calendar) i32;
pub extern fn zphp_cal_set_lenient(cal: *Calendar, lenient: i32) void;
pub extern fn zphp_cal_is_set(cal: *const Calendar, field: i32) i32;
pub extern fn zphp_cal_is_weekend(cal: *const Calendar) i32;
pub extern fn zphp_cal_is_weekend_at(cal: *const Calendar, date: f64, status: *UErrorCode) i32;
pub extern fn zphp_cal_get_repeated_wall_time_option(cal: *const Calendar) i32;
pub extern fn zphp_cal_get_skipped_wall_time_option(cal: *const Calendar) i32;
pub extern fn zphp_cal_set_repeated_wall_time_option(cal: *Calendar, option: i32) void;
pub extern fn zphp_cal_set_skipped_wall_time_option(cal: *Calendar, option: i32) void;

// gregorian calendars
pub extern fn zphp_gregcal_create(tz: *TimeZone, locale: [*:0]const u8, status: *UErrorCode) ?*Calendar;
pub extern fn zphp_gregcal_create_for_locale(locale: [*:0]const u8, status: *UErrorCode) ?*Calendar;
pub extern fn zphp_gregcal_create_date(n: i32, fields: [*]const i32, status: *UErrorCode) ?*Calendar;
pub extern fn zphp_gregcal_make_proleptic(cal: *Calendar, status: *UErrorCode) void;
pub extern fn zphp_gregcal_set_gregorian_change(cal: *Calendar, date: f64, status: *UErrorCode) void;
pub extern fn zphp_gregcal_get_gregorian_change(cal: *const Calendar) f64;
pub extern fn zphp_gregcal_is_leap_year(cal: *const Calendar, year: i32) i32;

// date formats
pub extern fn zphp_datefmt_open(time_style: i32, date_style: i32, locale: [*:0]const u8, pattern: ?[*]const UChar, pattern_len: i32, status: *UErrorCode) ?*UDateFormat;
pub extern fn zphp_datefmt_close(f: *UDateFormat) void;
pub extern fn zphp_datefmt_clone(f: *const UDateFormat, status: *UErrorCode) ?*UDateFormat;
pub extern fn zphp_datefmt_apply_pattern(f: *UDateFormat, localized: i32, pattern: [*]const UChar, len: i32) void;
pub extern fn zphp_datefmt_to_pattern(f: *const UDateFormat, localized: i32, buf: ?[*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_datefmt_format(f: *const UDateFormat, date: f64, buf: ?[*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_datefmt_parse(f: *const UDateFormat, text: [*]const UChar, len: i32, pos: ?*i32, status: *UErrorCode) f64;
pub extern fn zphp_datefmt_parse_calendar(f: *const UDateFormat, text: [*]const UChar, len: i32, pos: ?*i32, status: *UErrorCode) void;
pub extern fn zphp_datefmt_calendar(f: *const UDateFormat) *Calendar;
pub extern fn zphp_datefmt_get_locale(f: *const UDateFormat, locale_type: i32, status: *UErrorCode) ?[*:0]const u8;
pub extern fn zphp_datefmt_is_lenient(f: *const UDateFormat) i32;
pub extern fn zphp_datefmt_set_lenient(f: *UDateFormat, lenient: i32) void;
pub extern fn zphp_datefmt_time_zone_id(f: *const UDateFormat) *UStr;
pub extern fn zphp_datefmt_get_time_zone(f: *const UDateFormat) ?*TimeZone;
pub extern fn zphp_datefmt_adopt_time_zone(f: *UDateFormat, tz: *TimeZone) void;
pub extern fn zphp_datefmt_get_calendar_clone(f: *const UDateFormat) ?*Calendar;
pub extern fn zphp_datefmt_adopt_calendar(f: *UDateFormat, cal: *Calendar) void;
pub extern fn zphp_datefmt_set_calendar(f: *UDateFormat, cal: *const Calendar) void;
pub extern fn zphp_datefmt_format_object(pattern: ?[*]const UChar, pattern_len: i32, date_style: i32, time_style: i32, locale: [*:0]const u8, cal: *Calendar, tz: *TimeZone, date: f64, status: *UErrorCode) ?*UStr;
pub extern fn zphp_datefmt_array_millis(f: *const UDateFormat, y: i32, mo: i32, d: i32, h: i32, mi: i32, s: i32, status: *UErrorCode) f64;
pub extern fn zphp_fmtcal_get(cal: *const Calendar, field: i32, status: *UErrorCode) i32;
pub extern fn zphp_fmtcal_in_daylight_time(cal: *const Calendar, status: *UErrorCode) i32;
pub extern fn zphp_fmtcal_get_millis(cal: *const Calendar, status: *UErrorCode) f64;

// pattern generators
pub extern fn zphp_dtpg_create(locale: [*:0]const u8, status: *UErrorCode) ?*DateTimePatternGenerator;
pub extern fn zphp_dtpg_clone(g: *const DateTimePatternGenerator) ?*DateTimePatternGenerator;
pub extern fn zphp_dtpg_delete(g: *DateTimePatternGenerator) void;
pub extern fn zphp_dtpg_static_skeleton(p: [*]const UChar, len: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_dtpg_static_base_skeleton(p: [*]const UChar, len: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_dtpg_best_pattern(g: *DateTimePatternGenerator, skeleton: *const UStr, status: *UErrorCode) *UStr;

// locales (icu_locale_shim.cpp)
pub const UEnumeration = opaque {};
pub extern fn zphp_loc_get_tag(which: i32, loc: [*:0]const u8, buf: [*]u8, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_loc_get_display(which: i32, loc: [*:0]const u8, disp: [*:0]const u8, buf: [*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_loc_get_display_keyword(kw: [*:0]const u8, disp: [*:0]const u8, buf: [*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_loc_get_display_keyword_value(loc: [*:0]const u8, kw: [*:0]const u8, disp: [*:0]const u8, buf: [*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_loc_open_keywords(loc: [*:0]const u8, status: *UErrorCode) ?*UEnumeration;
pub extern fn zphp_loc_get_keyword_value(loc: [*:0]const u8, kw: [*:0]const u8, buf: [*]u8, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_uenum_next(e: *UEnumeration, len: *i32, status: *UErrorCode) ?[*:0]const u8;
pub extern fn zphp_uenum_close(e: ?*UEnumeration) void;
pub extern fn zphp_ures_open_available_locales(status: *UErrorCode) ?*UEnumeration;
pub extern fn zphp_loc_accept_language_from_http(buf: [*]u8, cap: i32, out_result: *i32, http: [*:0]const u8, available: ?*UEnumeration, status: *UErrorCode) i32;
pub extern fn zphp_loc_accept_failed() i32;
pub extern fn zphp_loc_is_right_to_left(loc: [*:0]const u8) i32;
pub extern fn zphp_loc_add_likely_subtags(loc: [*:0]const u8, buf: [*]u8, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_loc_minimize_subtags(loc: [*:0]const u8, buf: [*]u8, cap: i32, status: *UErrorCode) i32;

// collators
pub const UCollator = opaque {};
pub extern fn zphp_coll_open(loc: [*:0]const u8, status: *UErrorCode) ?*UCollator;
pub extern fn zphp_coll_close(c: *UCollator) void;
pub extern fn zphp_coll_get_attribute(c: *const UCollator, attr: i32, status: *UErrorCode) i32;
pub extern fn zphp_coll_set_attribute(c: *UCollator, attr: i32, value: i32, status: *UErrorCode) void;
pub extern fn zphp_coll_get_strength(c: *const UCollator) i32;
pub extern fn zphp_coll_set_strength(c: *UCollator, strength: i32) void;
pub extern fn zphp_coll_get_locale_by_type(c: *const UCollator, t: i32, status: *UErrorCode) ?[*:0]const u8;
pub extern fn zphp_coll_strcoll(c: *const UCollator, a: [*]const UChar, alen: i32, b: [*]const UChar, blen: i32) i32;
pub extern fn zphp_coll_get_sort_key(c: *const UCollator, s: [*]const UChar, len: i32, buf: ?[*]u8, cap: i32) i32;
pub extern fn zphp_coll_isspace(c: i32) i32;

// number formats (icu_fmt_shim.cpp)
pub const NumberFormat = opaque {};
pub const Formattable = opaque {};
pub extern fn zphp_numfmt_create(locale: [*:0]const u8, style: i32, pattern: ?[*]const UChar, len: i32, status: *UErrorCode) ?*NumberFormat;
pub extern fn zphp_numfmt_clone(nf: *const NumberFormat) ?*NumberFormat;
pub extern fn zphp_numfmt_delete(nf: *NumberFormat) void;
pub extern fn zphp_numfmt_get_attribute(nf: *const NumberFormat, attr: i32) i32;
pub extern fn zphp_numfmt_get_double_attribute(nf: *const NumberFormat, attr: i32) f64;
pub extern fn zphp_numfmt_set_attribute(nf: *NumberFormat, attr: i32, value: i32) void;
pub extern fn zphp_numfmt_set_double_attribute(nf: *NumberFormat, attr: i32, value: f64) void;
pub extern fn zphp_numfmt_get_text_attribute(nf: *const NumberFormat, attr: i32, buf: [*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_numfmt_set_text_attribute(nf: *NumberFormat, attr: i32, value: [*]const UChar, len: i32, status: *UErrorCode) void;
pub extern fn zphp_numfmt_symbol_count() i32;
pub extern fn zphp_numfmt_get_symbol(nf: *const NumberFormat, symbol: i32, buf: [*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_numfmt_set_symbol(nf: *NumberFormat, symbol: i32, value: [*]const UChar, len: i32, status: *UErrorCode) void;
pub extern fn zphp_numfmt_to_pattern(nf: *const NumberFormat, buf: [*]UChar, cap: i32, status: *UErrorCode) i32;
pub extern fn zphp_numfmt_apply_pattern(nf: *NumberFormat, pattern: [*]const UChar, len: i32, line: *i32, offset: *i32, status: *UErrorCode) void;
pub extern fn zphp_numfmt_get_locale_by_type(nf: *const NumberFormat, t: i32, status: *UErrorCode) ?[*:0]const u8;
pub extern fn zphp_numfmt_format_int32(nf: *const NumberFormat, v: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_numfmt_format_int64(nf: *const NumberFormat, v: i64, status: *UErrorCode) *UStr;
pub extern fn zphp_numfmt_format_double(nf: *const NumberFormat, v: f64, status: *UErrorCode) *UStr;
pub extern fn zphp_numfmt_format_currency(nf: *const NumberFormat, number: f64, currency: [*]const UChar, len: i32, status: *UErrorCode) ?*UStr;
pub extern fn zphp_numfmt_parse(nf: *const NumberFormat, text: [*]const UChar, len: i32, position: i32, index: *i32, error_index: *i32) *Formattable;
pub extern fn zphp_fmtable_delete(f: *Formattable) void;
pub extern fn zphp_fmtable_get_long(f: *const Formattable, status: *UErrorCode) i32;
pub extern fn zphp_fmtable_get_int64(f: *const Formattable, status: *UErrorCode) i64;
pub extern fn zphp_fmtable_get_double(f: *const Formattable, status: *UErrorCode) f64;
pub extern fn zphp_numfmt_parse_currency(nf: *const NumberFormat, text: [*]const UChar, len: i32, position: i32, index: *i32, number: *f64, currency: *?*UStr, status: *UErrorCode) i32;

// message formats
pub const UMessageFormat = opaque {};
pub const MfArgs = opaque {};
// UParseError
pub const UParseError = extern struct {
    line: i32 = 0,
    offset: i32 = 0,
    preContext: [16]UChar = @splat(0),
    postContext: [16]UChar = @splat(0),
};
pub const U_PARSE_ERROR: UErrorCode = 9;
pub const U_INVALID_FORMAT_ERROR: UErrorCode = 3;
pub const U_ARGUMENT_TYPE_MISMATCH: UErrorCode = 0x1010c;
pub const U_PATTERN_SYNTAX_ERROR: UErrorCode = 0x10107;
pub extern fn zphp_mf_open(pattern: ?[*]const UChar, len: i32, locale: [*:0]const u8, pe: ?*UParseError, status: *UErrorCode) ?*UMessageFormat;
pub extern fn zphp_mf_close(f: ?*UMessageFormat) void;
pub extern fn zphp_mf_clone(f: *const UMessageFormat, status: *UErrorCode) ?*UMessageFormat;
pub extern fn zphp_mf_apply_pattern(f: *UMessageFormat, pattern: ?[*]const UChar, len: i32, pe: *UParseError, status: *UErrorCode) void;
pub extern fn zphp_mf_get_locale(f: *const UMessageFormat) [*:0]const u8;
pub extern fn zphp_mf_uses_named_arguments(f: *const UMessageFormat) i32;
pub extern fn zphp_mf_arg_type_list(f: *const UMessageFormat, out: [*]i32, cap: i32) i32;
pub extern fn zphp_mf_part_count(f: *const UMessageFormat) i32;
pub extern fn zphp_mf_part(f: *const UMessageFormat, i: i32, t: *i32, arg_type: *i32, value: *i32) void;
pub extern fn zphp_mf_part_substring(f: *const UMessageFormat, i: i32) *UStr;
pub extern fn zphp_mf_date_format_count(f: *const UMessageFormat) i32;
pub extern fn zphp_mf_adopt_time_zone(f: *UMessageFormat, tz: *const TimeZone) void;
pub extern fn zphp_mf_args_new(count: i32) *MfArgs;
pub extern fn zphp_mf_args_free(a: *MfArgs) void;
pub extern fn zphp_mf_args_set_name(a: *MfArgs, i: i32, name: [*]const UChar, len: i32) void;
pub extern fn zphp_mf_args_set_string(a: *MfArgs, i: i32, s: [*]const UChar, len: i32) void;
pub extern fn zphp_mf_args_set_double(a: *MfArgs, i: i32, d: f64) void;
pub extern fn zphp_mf_args_set_long(a: *MfArgs, i: i32, l: i32) void;
pub extern fn zphp_mf_args_set_int64(a: *MfArgs, i: i32, l: i64) void;
pub extern fn zphp_mf_args_set_date(a: *MfArgs, i: i32, d: f64) void;
pub extern fn zphp_mf_format(f: *const UMessageFormat, a: *MfArgs, count: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_mf_parse(f: *const UMessageFormat, src: [*]const UChar, len: i32, count: *i32, status: *UErrorCode) ?*Formattable;
pub extern fn zphp_mf_results_free(r: *Formattable) void;
pub extern fn zphp_mf_result_type(r: *const Formattable, i: i32) i32;
pub extern fn zphp_mf_result_date(r: *const Formattable, i: i32) f64;
pub extern fn zphp_mf_result_double(r: *const Formattable, i: i32) f64;
pub extern fn zphp_mf_result_long(r: *const Formattable, i: i32) i32;
pub extern fn zphp_mf_result_int64(r: *const Formattable, i: i32) i64;
pub extern fn zphp_mf_result_string(r: *const Formattable, i: i32) *UStr;

// list and number range formats
pub const ListFormatter = opaque {};
pub const RangeFormatter = opaque {};
pub extern fn zphp_listfmt_create(locale: [*:0]const u8, t: i32, width: i32, status: *UErrorCode) ?*ListFormatter;
pub extern fn zphp_listfmt_delete(lf: *ListFormatter) void;
pub extern fn zphp_listfmt_format(lf: *const ListFormatter, items: [*]const [*]const UChar, lens: [*]const i32, count: i32, status: *UErrorCode) *UStr;
pub extern fn zphp_rangefmt_create(skeleton: [*]const u8, len: i32, locale: [*:0]const u8, collapse: i32, fallback: i32, status: *UErrorCode) ?*RangeFormatter;
pub extern fn zphp_rangefmt_delete(f: *RangeFormatter) void;
pub extern fn zphp_rangefmt_format(f: *const RangeFormatter, start_double: i32, start_d: f64, start_l: i64, end_double: i32, end_d: f64, end_l: i64, status: *UErrorCode) *UStr;

// the code units of a UStr
pub fn ustrSlice(s: *const UStr) []const UChar {
    var len: i32 = 0;
    const p = zphp_ustr_buffer(s, &len) orelse return &.{};
    return p[0..@intCast(len)];
}
