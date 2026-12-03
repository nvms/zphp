// the parts of ICU's C++ API php's intl date stack calls (calendar/,
// timezone/, dateformat/, common/), behind plain extern "C" functions the
// Zig port calls. objects cross as opaque pointers; strings come back as a
// heap UnicodeString (zphp_ustr_*) the caller frees

#include <unicode/calendar.h>
#include <unicode/datefmt.h>
#include <unicode/dtptngen.h>
#include <unicode/gregocal.h>
#include <unicode/locid.h>
#include <unicode/smpdtfmt.h>
#include <unicode/strenum.h>
#include <unicode/timezone.h>
#include <unicode/ucal.h>
#include <unicode/udat.h>
#include <unicode/uidna.h>
#include <unicode/uloc.h>
#include <unicode/utypes.h>
#include <unicode/unistr.h>
#include <unicode/uvernum.h>
#include <stdint.h>
#include <string.h>
#include <limits>

using icu::Calendar;
using icu::DateFormat;
using icu::DateTimePatternGenerator;
using icu::GregorianCalendar;
using icu::Locale;
using icu::SimpleDateFormat;
using icu::StringEnumeration;
using icu::TimeZone;
using icu::UnicodeString;

typedef UnicodeString zphp_ustr;

extern "C" {

// ---------------------------------------------------------------- versions

const char *zphp_icu_version(void) { return U_ICU_VERSION; }
// older ICUs have no data version
const char *zphp_icu_data_version(void) {
#ifdef U_ICU_DATA_VERSION
    return U_ICU_DATA_VERSION;
#else
    return NULL;
#endif
}
int32_t zphp_icu_version_major(void) { return U_ICU_VERSION_MAJOR_NUM; }
int32_t zphp_ucal_field_count(void) { return UCAL_FIELD_COUNT; }

// ---------------------------------------------------------------- strings

void zphp_ustr_free(zphp_ustr *s) { delete s; }

const UChar *zphp_ustr_buffer(const zphp_ustr *s, int32_t *len) {
    *len = s->length();
    return s->getBuffer();
}

int32_t zphp_ustr_is_bogus(const zphp_ustr *s) { return s->isBogus(); }

// ---------------------------------------------------------------- locales

// Locale::createFromName: whether it is bogus and its ISO 639-2 code's length
void zphp_locale_check(const char *name, int32_t *bogus, int32_t *iso3_len) {
    Locale l = Locale::createFromName(name);
    *bogus = l.isBogus();
    *iso3_len = (int32_t)strlen(l.getISO3Language());
}

// ---------------------------------------------------------------- enumerations

void zphp_strenum_delete(StringEnumeration *se) { delete se; }

int32_t zphp_strenum_count(StringEnumeration *se, UErrorCode *status) { return se->count(*status); }

const char *zphp_strenum_next(StringEnumeration *se, int32_t *len, UErrorCode *status) {
    return se->next(len, *status);
}

void zphp_strenum_reset(StringEnumeration *se, UErrorCode *status) { se->reset(*status); }

// ---------------------------------------------------------------- time zones

TimeZone *zphp_tz_create(const UChar *id, int32_t len) {
    return TimeZone::createTimeZone(UnicodeString(id, len));
}

// createTimeZone(UnicodeString(id, len, US_INV)) for an invariant-char id
TimeZone *zphp_tz_create_inv(const char *id, int32_t len) {
    return TimeZone::createTimeZone(UnicodeString(id, len, US_INV));
}

TimeZone *zphp_tz_create_default(void) { return TimeZone::createDefault(); }
TimeZone *zphp_tz_gmt(void) { return TimeZone::getGMT()->clone(); }
TimeZone *zphp_tz_unknown(void) { return TimeZone::getUnknown().clone(); }
TimeZone *zphp_tz_clone(const TimeZone *tz) { return tz->clone(); }
void zphp_tz_delete(TimeZone *tz) { delete tz; }

int32_t zphp_tz_is_unknown(const TimeZone *tz) { return *tz == TimeZone::getUnknown(); }
int32_t zphp_tz_equals(const TimeZone *a, const TimeZone *b) { return *a == *b; }

zphp_ustr *zphp_tz_get_id(const TimeZone *tz) {
    UnicodeString *s = new UnicodeString();
    tz->getID(*s);
    return s;
}

int32_t zphp_tz_use_daylight_time(const TimeZone *tz) { return tz->useDaylightTime(); }

void zphp_tz_get_offset(const TimeZone *tz, double date, int32_t local, int32_t *raw, int32_t *dst, UErrorCode *status) {
    tz->getOffset((UDate)date, (UBool)local, *raw, *dst, *status);
}

int32_t zphp_tz_get_raw_offset(const TimeZone *tz) { return tz->getRawOffset(); }
int32_t zphp_tz_has_same_rules(const TimeZone *a, const TimeZone *b) { return a->hasSameRules(*b); }
int32_t zphp_tz_get_dst_savings(const TimeZone *tz) { return tz->getDSTSavings(); }

zphp_ustr *zphp_tz_get_display_name(const TimeZone *tz, int32_t daylight, int32_t type, const char *locale) {
    UnicodeString *s = new UnicodeString();
    tz->getDisplayName((UBool)daylight, (TimeZone::EDisplayType)type, Locale::createFromName(locale), *s);
    return s;
}

int32_t zphp_tz_count_equivalent_ids(const UChar *id, int32_t len) {
    return TimeZone::countEquivalentIDs(UnicodeString(id, len));
}

zphp_ustr *zphp_tz_get_equivalent_id(const UChar *id, int32_t len, int32_t index) {
    return new UnicodeString(TimeZone::getEquivalentID(UnicodeString(id, len), index));
}

zphp_ustr *zphp_tz_get_canonical_id(const UChar *id, int32_t len, int32_t *is_system, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    UBool sys = false;
    TimeZone::getCanonicalID(UnicodeString(id, len), *s, sys, *status);
    *is_system = sys;
    return s;
}

zphp_ustr *zphp_tz_get_iana_id(const UChar *id, int32_t len, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
#if U_ICU_VERSION_MAJOR_NUM >= 74
    TimeZone::getIanaID(UnicodeString(id, len), *s, *status);
#else
    *status = U_UNSUPPORTED_ERROR;
#endif
    return s;
}

int32_t zphp_tz_get_region(const UChar *id, int32_t len, char *buf, int32_t cap, UErrorCode *status) {
    return TimeZone::getRegion(UnicodeString(id, len), buf, cap, *status);
}

const char *zphp_tz_get_tz_data_version(UErrorCode *status) { return TimeZone::getTZDataVersion(*status); }

zphp_ustr *zphp_tz_get_windows_id(const UChar *id, int32_t len, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    TimeZone::getWindowsID(UnicodeString(id, len), *s, *status);
    return s;
}

zphp_ustr *zphp_tz_get_id_for_windows_id(const UChar *id, int32_t len, const char *region, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    TimeZone::getIDForWindowsID(UnicodeString(id, len), region, *s, *status);
    return s;
}

StringEnumeration *zphp_tz_create_enumeration(void) { return TimeZone::createEnumeration(); }
StringEnumeration *zphp_tz_create_enumeration_country(const char *country) { return TimeZone::createEnumeration(country); }
StringEnumeration *zphp_tz_create_enumeration_offset(int32_t offset) { return TimeZone::createEnumeration(offset); }

StringEnumeration *zphp_tz_create_id_enumeration(int32_t type, const char *region, const int32_t *offset, UErrorCode *status) {
    return TimeZone::createTimeZoneIDEnumeration((USystemTimeZoneType)type, region, offset, *status);
}

// ---------------------------------------------------------------- calendars

Calendar *zphp_cal_create_instance(TimeZone *tz, const char *locale, UErrorCode *status) {
    return Calendar::createInstance(tz, Locale::createFromName(locale), *status);
}

Calendar *zphp_cal_create_for_locale(const char *locale, UErrorCode *status) {
    return Calendar::createInstance(Locale::createFromName(locale), *status);
}

int32_t zphp_cal_is_gregorian(const Calendar *cal) {
    return cal->getDynamicClassID() == GregorianCalendar::getStaticClassID();
}

Calendar *zphp_cal_clone(const Calendar *cal) { return cal->clone(); }
void zphp_cal_delete(Calendar *cal) { delete cal; }

double zphp_cal_get_now(void) { return (double)Calendar::getNow(); }

int32_t zphp_cal_available_locale_count(void) {
    int32_t count;
    Calendar::getAvailableLocales(count);
    return count;
}

const char *zphp_cal_available_locale(int32_t i) {
    int32_t count;
    const Locale *locales = Calendar::getAvailableLocales(count);
    return locales[i].getName();
}

StringEnumeration *zphp_cal_keyword_values(const char *key, const char *locale, int32_t common, UErrorCode *status) {
    return Calendar::getKeywordValuesForLocale(key, Locale::createFromName(locale), (UBool)common, *status);
}

int32_t zphp_cal_get(const Calendar *cal, int32_t field, UErrorCode *status) {
    return cal->get((UCalendarDateFields)field, *status);
}

int32_t zphp_cal_get_actual_maximum(const Calendar *cal, int32_t field, UErrorCode *status) {
    return cal->getActualMaximum((UCalendarDateFields)field, *status);
}

int32_t zphp_cal_get_actual_minimum(const Calendar *cal, int32_t field, UErrorCode *status) {
    return cal->getActualMinimum((UCalendarDateFields)field, *status);
}

int32_t zphp_cal_get_greatest_minimum(const Calendar *cal, int32_t field) { return cal->getGreatestMinimum((UCalendarDateFields)field); }
int32_t zphp_cal_get_least_maximum(const Calendar *cal, int32_t field) { return cal->getLeastMaximum((UCalendarDateFields)field); }
int32_t zphp_cal_get_maximum(const Calendar *cal, int32_t field) { return cal->getMaximum((UCalendarDateFields)field); }
int32_t zphp_cal_get_minimum(const Calendar *cal, int32_t field) { return cal->getMinimum((UCalendarDateFields)field); }

double zphp_cal_get_time(const Calendar *cal, UErrorCode *status) { return (double)cal->getTime(*status); }
void zphp_cal_set_time(Calendar *cal, double t, UErrorCode *status) { cal->setTime((UDate)t, *status); }

void zphp_cal_add(Calendar *cal, int32_t field, int32_t amount, UErrorCode *status) {
    cal->add((UCalendarDateFields)field, amount, *status);
}

void zphp_cal_roll(Calendar *cal, int32_t field, int32_t amount, UErrorCode *status) {
    cal->roll((UCalendarDateFields)field, amount, *status);
}

void zphp_cal_adopt_time_zone(Calendar *cal, TimeZone *tz) { cal->adoptTimeZone(tz); }
TimeZone *zphp_cal_get_time_zone(const Calendar *cal) { return cal->getTimeZone().clone(); }
const TimeZone *zphp_cal_time_zone_ref(const Calendar *cal) { return &cal->getTimeZone(); }

int32_t zphp_cal_after(const Calendar *cal, const Calendar *when, UErrorCode *status) { return cal->after(*when, *status); }
int32_t zphp_cal_before(const Calendar *cal, const Calendar *when, UErrorCode *status) { return cal->before(*when, *status); }
int32_t zphp_cal_equals(const Calendar *cal, const Calendar *other, UErrorCode *status) { return cal->equals(*other, *status); }
int32_t zphp_cal_is_equivalent_to(const Calendar *cal, const Calendar *other) { return cal->isEquivalentTo(*other); }

void zphp_cal_set_field(Calendar *cal, int32_t field, int32_t value) { cal->set((UCalendarDateFields)field, value); }
void zphp_cal_set3(Calendar *cal, int32_t y, int32_t m, int32_t d) { cal->set(y, m, d); }
void zphp_cal_set5(Calendar *cal, int32_t y, int32_t m, int32_t d, int32_t h, int32_t mi) { cal->set(y, m, d, h, mi); }
void zphp_cal_set6(Calendar *cal, int32_t y, int32_t m, int32_t d, int32_t h, int32_t mi, int32_t s) { cal->set(y, m, d, h, mi, s); }

void zphp_cal_clear(Calendar *cal) { cal->clear(); }
void zphp_cal_clear_field(Calendar *cal, int32_t field) { cal->clear((UCalendarDateFields)field); }

int32_t zphp_cal_field_difference(Calendar *cal, double when, int32_t field, UErrorCode *status) {
    return cal->fieldDifference((UDate)when, (UCalendarDateFields)field, *status);
}

int32_t zphp_cal_get_day_of_week_type(const Calendar *cal, int32_t dow, UErrorCode *status) {
    return cal->getDayOfWeekType((UCalendarDaysOfWeek)dow, *status);
}

int32_t zphp_cal_get_first_day_of_week(const Calendar *cal, UErrorCode *status) { return cal->getFirstDayOfWeek(*status); }
void zphp_cal_set_first_day_of_week(Calendar *cal, int32_t dow) { cal->setFirstDayOfWeek((UCalendarDaysOfWeek)dow); }
int32_t zphp_cal_get_minimal_days_in_first_week(const Calendar *cal) { return cal->getMinimalDaysInFirstWeek(); }
void zphp_cal_set_minimal_days_in_first_week(Calendar *cal, int32_t days) { cal->setMinimalDaysInFirstWeek((uint8_t)days); }

// the locale's name copied into buf (ULOC_FULLNAME_CAPACITY bytes)
void zphp_cal_get_locale(const Calendar *cal, int32_t type, char *buf, int32_t cap, UErrorCode *status) {
    Locale l = cal->getLocale((ULocDataLocaleType)type, *status);
    buf[0] = 0;
    if (U_SUCCESS(*status)) {
        strncpy(buf, l.getName(), cap - 1);
        buf[cap - 1] = 0;
    }
}

const char *zphp_cal_get_type(const Calendar *cal) { return cal->getType(); }

int32_t zphp_cal_get_weekend_transition(const Calendar *cal, int32_t dow, UErrorCode *status) {
    return cal->getWeekendTransition((UCalendarDaysOfWeek)dow, *status);
}

int32_t zphp_cal_in_daylight_time(const Calendar *cal, UErrorCode *status) { return cal->inDaylightTime(*status); }
int32_t zphp_cal_is_lenient(const Calendar *cal) { return cal->isLenient(); }
void zphp_cal_set_lenient(Calendar *cal, int32_t lenient) { cal->setLenient((UBool)lenient); }
int32_t zphp_cal_is_set(const Calendar *cal, int32_t field) { return cal->isSet((UCalendarDateFields)field); }
int32_t zphp_cal_is_weekend(const Calendar *cal) { return cal->isWeekend(); }

int32_t zphp_cal_is_weekend_at(const Calendar *cal, double date, UErrorCode *status) {
    return cal->isWeekend((UDate)date, *status);
}

int32_t zphp_cal_get_repeated_wall_time_option(const Calendar *cal) { return cal->getRepeatedWallTimeOption(); }
int32_t zphp_cal_get_skipped_wall_time_option(const Calendar *cal) { return cal->getSkippedWallTimeOption(); }
void zphp_cal_set_repeated_wall_time_option(Calendar *cal, int32_t o) { cal->setRepeatedWallTimeOption((UCalendarWallTimeOption)o); }
void zphp_cal_set_skipped_wall_time_option(Calendar *cal, int32_t o) { cal->setSkippedWallTimeOption((UCalendarWallTimeOption)o); }

// ---------------------------------------------------------------- gregorian calendars

Calendar *zphp_gregcal_create(TimeZone *tz, const char *locale, UErrorCode *status) {
    return new GregorianCalendar(tz, Locale::createFromName(locale), *status);
}

Calendar *zphp_gregcal_create_for_locale(const char *locale, UErrorCode *status) {
    return new GregorianCalendar(Locale::createFromName(locale), *status);
}

// the date variants (3, 5 or 6 fields)
Calendar *zphp_gregcal_create_date(int32_t n, const int32_t *f, UErrorCode *status) {
    if (n == 3) return new GregorianCalendar(f[0], f[1], f[2], *status);
    if (n == 5) return new GregorianCalendar(f[0], f[1], f[2], f[3], f[4], *status);
    return new GregorianCalendar(f[0], f[1], f[2], f[3], f[4], f[5], *status);
}

// a proleptic gregorian calendar: the julian cutover at -infinity
void zphp_gregcal_make_proleptic(Calendar *cal, UErrorCode *status) {
    static_cast<GregorianCalendar *>(cal)->setGregorianChange(-std::numeric_limits<double>::infinity(), *status);
}

void zphp_gregcal_set_gregorian_change(Calendar *cal, double date, UErrorCode *status) {
    static_cast<GregorianCalendar *>(cal)->setGregorianChange((UDate)date, *status);
}

double zphp_gregcal_get_gregorian_change(const Calendar *cal) {
    return (double)static_cast<const GregorianCalendar *>(cal)->getGregorianChange();
}

int32_t zphp_gregcal_is_leap_year(const Calendar *cal, int32_t year) {
    return static_cast<const GregorianCalendar *>(cal)->isLeapYear(year);
}

// ---------------------------------------------------------------- date formats

UDateFormat *zphp_datefmt_open(int32_t time_style, int32_t date_style, const char *locale, const UChar *pattern, int32_t pattern_len, UErrorCode *status) {
    return udat_open((UDateFormatStyle)time_style, (UDateFormatStyle)date_style, locale, NULL, 0, pattern, pattern_len, status);
}

void zphp_datefmt_close(UDateFormat *f) { udat_close(f); }
UDateFormat *zphp_datefmt_clone(const UDateFormat *f, UErrorCode *status) { return udat_clone(f, status); }

void zphp_datefmt_apply_pattern(UDateFormat *f, int32_t localized, const UChar *pattern, int32_t len) {
    udat_applyPattern(f, (UBool)localized, pattern, len);
}

int32_t zphp_datefmt_to_pattern(const UDateFormat *f, int32_t localized, UChar *buf, int32_t cap, UErrorCode *status) {
    return udat_toPattern(f, (UBool)localized, buf, cap, status);
}

int32_t zphp_datefmt_format(const UDateFormat *f, double date, UChar *buf, int32_t cap, UErrorCode *status) {
    return udat_format(f, (UDate)date, buf, cap, NULL, status);
}

double zphp_datefmt_parse(const UDateFormat *f, const UChar *text, int32_t len, int32_t *pos, UErrorCode *status) {
    return (double)udat_parse(f, text, len, pos, status);
}

// udat_parseCalendar into the formatter's own calendar, which keeps what
// was parsed
void zphp_datefmt_parse_calendar(const UDateFormat *f, const UChar *text, int32_t len, int32_t *pos, UErrorCode *status) {
    UCalendar *cal = (UCalendar *)udat_getCalendar(f);
    udat_parseCalendar(f, cal, text, len, pos, status);
}

// the formatter's own calendar (a Calendar behind the C API's UCalendar)
Calendar *zphp_datefmt_calendar(const UDateFormat *f) { return (Calendar *)udat_getCalendar(f); }

const char *zphp_datefmt_get_locale(const UDateFormat *f, int32_t type, UErrorCode *status) {
    return udat_getLocaleByType(f, (ULocDataLocaleType)type, status);
}

int32_t zphp_datefmt_is_lenient(const UDateFormat *f) { return udat_isLenient(f); }
void zphp_datefmt_set_lenient(UDateFormat *f, int32_t lenient) { udat_setLenient(f, (UBool)lenient); }

zphp_ustr *zphp_datefmt_time_zone_id(const UDateFormat *f) {
    UnicodeString *s = new UnicodeString();
    ((const DateFormat *)f)->getTimeZone().getID(*s);
    return s;
}

TimeZone *zphp_datefmt_get_time_zone(const UDateFormat *f) { return ((const DateFormat *)f)->getTimeZone().clone(); }
void zphp_datefmt_adopt_time_zone(UDateFormat *f, TimeZone *tz) { ((DateFormat *)f)->adoptTimeZone(tz); }

Calendar *zphp_datefmt_get_calendar_clone(const UDateFormat *f) {
    const Calendar *cal = ((const DateFormat *)f)->getCalendar();
    return cal ? cal->clone() : NULL;
}

void zphp_datefmt_adopt_calendar(UDateFormat *f, Calendar *cal) { ((DateFormat *)f)->adoptCalendar(cal); }
void zphp_datefmt_set_calendar(UDateFormat *f, const Calendar *cal) { ((DateFormat *)f)->setCalendar(*cal); }

// datefmt_format_object's formatter: a SimpleDateFormat for a pattern, or the
// styles' DateFormat; adopts cal, then tz, and formats date
zphp_ustr *zphp_datefmt_format_object(const UChar *pattern, int32_t pattern_len, int32_t date_style, int32_t time_style,
                                      const char *locale, Calendar *cal, TimeZone *tz, double date, UErrorCode *status) {
    DateFormat *df;
    if (pattern) {
        df = new SimpleDateFormat(UnicodeString(pattern, pattern_len), Locale::createFromName(locale), *status);
        if (U_FAILURE(*status)) {
            delete df;
            delete cal;
            delete tz;
            return NULL;
        }
    } else {
        df = DateFormat::createDateTimeInstance((DateFormat::EStyle)date_style, (DateFormat::EStyle)time_style, Locale::createFromName(locale));
        if (df == NULL) {
            delete cal;
            delete tz;
            return NULL;
        }
    }
    df->adoptCalendar(cal);
    df->adoptTimeZone(tz);
    UnicodeString *s = new UnicodeString();
    df->format((UDate)date, *s);
    delete df;
    return s;
}

// the localtime fields of a calendar (ucal_get / ucal_inDaylightTime)
int32_t zphp_fmtcal_get(const Calendar *cal, int32_t field, UErrorCode *status) {
    return ucal_get((const UCalendar *)cal, (UCalendarDateFields)field, status);
}

int32_t zphp_fmtcal_in_daylight_time(const Calendar *cal, UErrorCode *status) {
    return ucal_inDaylightTime((const UCalendar *)cal, status);
}

double zphp_fmtcal_get_millis(const Calendar *cal, UErrorCode *status) {
    return (double)ucal_getMillis((const UCalendar *)cal, status);
}

// datefmt_format's array argument: a copy of the formatter's calendar set
// to the fields
double zphp_datefmt_array_millis(const UDateFormat *f, int32_t y, int32_t mo, int32_t d, int32_t h, int32_t mi, int32_t s, UErrorCode *status) {
    UCalendar *pcal = ucal_clone(udat_getCalendar(f), status);
    if (*status != U_ZERO_ERROR) {
        if (pcal) ucal_close(pcal);
        return 0;
    }
    ucal_setDateTime(pcal, y, mo, d, h, mi, s, status);
    double result = ucal_getMillis(pcal, status);
    ucal_close(pcal);
    return result;
}

int32_t zphp_fmtcal_clone_failed(const UDateFormat *f, UErrorCode *status) {
    UCalendar *pcal = ucal_clone(udat_getCalendar(f), status);
    if (pcal) ucal_close(pcal);
    return *status != U_ZERO_ERROR;
}

// ---------------------------------------------------------------- pattern generators

DateTimePatternGenerator *zphp_dtpg_create(const char *locale, UErrorCode *status) {
    return DateTimePatternGenerator::createInstance(Locale::createFromName(locale), *status);
}

DateTimePatternGenerator *zphp_dtpg_clone(const DateTimePatternGenerator *g) { return g->clone(); }
void zphp_dtpg_delete(DateTimePatternGenerator *g) { delete g; }

zphp_ustr *zphp_dtpg_static_skeleton(const UChar *p, int32_t len, UErrorCode *status) {
    return new UnicodeString(DateTimePatternGenerator::staticGetSkeleton(UnicodeString(p, len), *status));
}

zphp_ustr *zphp_dtpg_static_base_skeleton(const UChar *p, int32_t len, UErrorCode *status) {
    return new UnicodeString(DateTimePatternGenerator::staticGetBaseSkeleton(UnicodeString(p, len), *status));
}

zphp_ustr *zphp_dtpg_best_pattern(DateTimePatternGenerator *g, const zphp_ustr *skeleton, UErrorCode *status) {
    return new UnicodeString(g->getBestPattern(*skeleton, *status));
}

// ---------------------------------------------------------------- constants

// the global constants php's stubs register from ICU's macros (php_intl,
// collator and common stubs), in their order, as the linked headers define them
struct zphp_icu_constant {
    const char *name;
    int64_t value;
};

static const struct zphp_icu_constant zphp_icu_constants[] = {
    {"IDNA_DEFAULT", UIDNA_DEFAULT},
    {"IDNA_ALLOW_UNASSIGNED", UIDNA_ALLOW_UNASSIGNED},
    {"IDNA_USE_STD3_RULES", UIDNA_USE_STD3_RULES},
    {"IDNA_CHECK_BIDI", UIDNA_CHECK_BIDI},
    {"IDNA_CHECK_CONTEXTJ", UIDNA_CHECK_CONTEXTJ},
    {"IDNA_NONTRANSITIONAL_TO_ASCII", UIDNA_NONTRANSITIONAL_TO_ASCII},
    {"IDNA_NONTRANSITIONAL_TO_UNICODE", UIDNA_NONTRANSITIONAL_TO_UNICODE},
    {"INTL_IDNA_VARIANT_UTS46", 1},
    {"IDNA_ERROR_EMPTY_LABEL", UIDNA_ERROR_EMPTY_LABEL},
    {"IDNA_ERROR_LABEL_TOO_LONG", UIDNA_ERROR_LABEL_TOO_LONG},
    {"IDNA_ERROR_DOMAIN_NAME_TOO_LONG", UIDNA_ERROR_DOMAIN_NAME_TOO_LONG},
    {"IDNA_ERROR_LEADING_HYPHEN", UIDNA_ERROR_LEADING_HYPHEN},
    {"IDNA_ERROR_TRAILING_HYPHEN", UIDNA_ERROR_TRAILING_HYPHEN},
    {"IDNA_ERROR_HYPHEN_3_4", UIDNA_ERROR_HYPHEN_3_4},
    {"IDNA_ERROR_LEADING_COMBINING_MARK", UIDNA_ERROR_LEADING_COMBINING_MARK},
    {"IDNA_ERROR_DISALLOWED", UIDNA_ERROR_DISALLOWED},
    {"IDNA_ERROR_PUNYCODE", UIDNA_ERROR_PUNYCODE},
    {"IDNA_ERROR_LABEL_HAS_DOT", UIDNA_ERROR_LABEL_HAS_DOT},
    {"IDNA_ERROR_INVALID_ACE_LABEL", UIDNA_ERROR_INVALID_ACE_LABEL},
    {"IDNA_ERROR_BIDI", UIDNA_ERROR_BIDI},
    {"IDNA_ERROR_CONTEXTJ", UIDNA_ERROR_CONTEXTJ},
    {"ULOC_ACTUAL_LOCALE", ULOC_ACTUAL_LOCALE},
    {"ULOC_VALID_LOCALE", ULOC_VALID_LOCALE},
    {"U_USING_FALLBACK_WARNING", U_USING_FALLBACK_WARNING},
    {"U_ERROR_WARNING_START", U_ERROR_WARNING_START},
    {"U_USING_DEFAULT_WARNING", U_USING_DEFAULT_WARNING},
    {"U_SAFECLONE_ALLOCATED_WARNING", U_SAFECLONE_ALLOCATED_WARNING},
    {"U_STATE_OLD_WARNING", U_STATE_OLD_WARNING},
    {"U_STRING_NOT_TERMINATED_WARNING", U_STRING_NOT_TERMINATED_WARNING},
    {"U_SORT_KEY_TOO_SHORT_WARNING", U_SORT_KEY_TOO_SHORT_WARNING},
    {"U_AMBIGUOUS_ALIAS_WARNING", U_AMBIGUOUS_ALIAS_WARNING},
    {"U_DIFFERENT_UCA_VERSION", U_DIFFERENT_UCA_VERSION},
    {"U_ERROR_WARNING_LIMIT", U_ERROR_WARNING_LIMIT},
    {"U_ZERO_ERROR", U_ZERO_ERROR},
    {"U_ILLEGAL_ARGUMENT_ERROR", U_ILLEGAL_ARGUMENT_ERROR},
    {"U_MISSING_RESOURCE_ERROR", U_MISSING_RESOURCE_ERROR},
    {"U_INVALID_FORMAT_ERROR", U_INVALID_FORMAT_ERROR},
    {"U_FILE_ACCESS_ERROR", U_FILE_ACCESS_ERROR},
    {"U_INTERNAL_PROGRAM_ERROR", U_INTERNAL_PROGRAM_ERROR},
    {"U_MESSAGE_PARSE_ERROR", U_MESSAGE_PARSE_ERROR},
    {"U_MEMORY_ALLOCATION_ERROR", U_MEMORY_ALLOCATION_ERROR},
    {"U_INDEX_OUTOFBOUNDS_ERROR", U_INDEX_OUTOFBOUNDS_ERROR},
    {"U_PARSE_ERROR", U_PARSE_ERROR},
    {"U_INVALID_CHAR_FOUND", U_INVALID_CHAR_FOUND},
    {"U_TRUNCATED_CHAR_FOUND", U_TRUNCATED_CHAR_FOUND},
    {"U_ILLEGAL_CHAR_FOUND", U_ILLEGAL_CHAR_FOUND},
    {"U_INVALID_TABLE_FORMAT", U_INVALID_TABLE_FORMAT},
    {"U_INVALID_TABLE_FILE", U_INVALID_TABLE_FILE},
    {"U_BUFFER_OVERFLOW_ERROR", U_BUFFER_OVERFLOW_ERROR},
    {"U_UNSUPPORTED_ERROR", U_UNSUPPORTED_ERROR},
    {"U_RESOURCE_TYPE_MISMATCH", U_RESOURCE_TYPE_MISMATCH},
    {"U_ILLEGAL_ESCAPE_SEQUENCE", U_ILLEGAL_ESCAPE_SEQUENCE},
    {"U_UNSUPPORTED_ESCAPE_SEQUENCE", U_UNSUPPORTED_ESCAPE_SEQUENCE},
    {"U_NO_SPACE_AVAILABLE", U_NO_SPACE_AVAILABLE},
    {"U_CE_NOT_FOUND_ERROR", U_CE_NOT_FOUND_ERROR},
    {"U_PRIMARY_TOO_LONG_ERROR", U_PRIMARY_TOO_LONG_ERROR},
    {"U_STATE_TOO_OLD_ERROR", U_STATE_TOO_OLD_ERROR},
    {"U_TOO_MANY_ALIASES_ERROR", U_TOO_MANY_ALIASES_ERROR},
    {"U_ENUM_OUT_OF_SYNC_ERROR", U_ENUM_OUT_OF_SYNC_ERROR},
    {"U_INVARIANT_CONVERSION_ERROR", U_INVARIANT_CONVERSION_ERROR},
    {"U_INVALID_STATE_ERROR", U_INVALID_STATE_ERROR},
    {"U_COLLATOR_VERSION_MISMATCH", U_COLLATOR_VERSION_MISMATCH},
    {"U_USELESS_COLLATOR_ERROR", U_USELESS_COLLATOR_ERROR},
    {"U_NO_WRITE_PERMISSION", U_NO_WRITE_PERMISSION},
    {"U_STANDARD_ERROR_LIMIT", U_STANDARD_ERROR_LIMIT},
    {"U_BAD_VARIABLE_DEFINITION", U_BAD_VARIABLE_DEFINITION},
    {"U_PARSE_ERROR_START", U_PARSE_ERROR_START},
    {"U_MALFORMED_RULE", U_MALFORMED_RULE},
    {"U_MALFORMED_SET", U_MALFORMED_SET},
    {"U_MALFORMED_SYMBOL_REFERENCE", U_MALFORMED_SYMBOL_REFERENCE},
    {"U_MALFORMED_UNICODE_ESCAPE", U_MALFORMED_UNICODE_ESCAPE},
    {"U_MALFORMED_VARIABLE_DEFINITION", U_MALFORMED_VARIABLE_DEFINITION},
    {"U_MALFORMED_VARIABLE_REFERENCE", U_MALFORMED_VARIABLE_REFERENCE},
    {"U_MISMATCHED_SEGMENT_DELIMITERS", U_MISMATCHED_SEGMENT_DELIMITERS},
    {"U_MISPLACED_ANCHOR_START", U_MISPLACED_ANCHOR_START},
    {"U_MISPLACED_CURSOR_OFFSET", U_MISPLACED_CURSOR_OFFSET},
    {"U_MISPLACED_QUANTIFIER", U_MISPLACED_QUANTIFIER},
    {"U_MISSING_OPERATOR", U_MISSING_OPERATOR},
    {"U_MISSING_SEGMENT_CLOSE", U_MISSING_SEGMENT_CLOSE},
    {"U_MULTIPLE_ANTE_CONTEXTS", U_MULTIPLE_ANTE_CONTEXTS},
    {"U_MULTIPLE_CURSORS", U_MULTIPLE_CURSORS},
    {"U_MULTIPLE_POST_CONTEXTS", U_MULTIPLE_POST_CONTEXTS},
    {"U_TRAILING_BACKSLASH", U_TRAILING_BACKSLASH},
    {"U_UNDEFINED_SEGMENT_REFERENCE", U_UNDEFINED_SEGMENT_REFERENCE},
    {"U_UNDEFINED_VARIABLE", U_UNDEFINED_VARIABLE},
    {"U_UNQUOTED_SPECIAL", U_UNQUOTED_SPECIAL},
    {"U_UNTERMINATED_QUOTE", U_UNTERMINATED_QUOTE},
    {"U_RULE_MASK_ERROR", U_RULE_MASK_ERROR},
    {"U_MISPLACED_COMPOUND_FILTER", U_MISPLACED_COMPOUND_FILTER},
    {"U_MULTIPLE_COMPOUND_FILTERS", U_MULTIPLE_COMPOUND_FILTERS},
    {"U_INVALID_RBT_SYNTAX", U_INVALID_RBT_SYNTAX},
    {"U_INVALID_PROPERTY_PATTERN", U_INVALID_PROPERTY_PATTERN},
    {"U_MALFORMED_PRAGMA", U_MALFORMED_PRAGMA},
    {"U_UNCLOSED_SEGMENT", U_UNCLOSED_SEGMENT},
    {"U_ILLEGAL_CHAR_IN_SEGMENT", U_ILLEGAL_CHAR_IN_SEGMENT},
    {"U_VARIABLE_RANGE_EXHAUSTED", U_VARIABLE_RANGE_EXHAUSTED},
    {"U_VARIABLE_RANGE_OVERLAP", U_VARIABLE_RANGE_OVERLAP},
    {"U_ILLEGAL_CHARACTER", U_ILLEGAL_CHARACTER},
    {"U_INTERNAL_TRANSLITERATOR_ERROR", U_INTERNAL_TRANSLITERATOR_ERROR},
    {"U_INVALID_ID", U_INVALID_ID},
    {"U_INVALID_FUNCTION", U_INVALID_FUNCTION},
    {"U_PARSE_ERROR_LIMIT", U_PARSE_ERROR_LIMIT},
    {"U_UNEXPECTED_TOKEN", U_UNEXPECTED_TOKEN},
    {"U_FMT_PARSE_ERROR_START", U_FMT_PARSE_ERROR_START},
    {"U_MULTIPLE_DECIMAL_SEPARATORS", U_MULTIPLE_DECIMAL_SEPARATORS},
    // php keeps the misspelling as a deprecated alias
    {"U_MULTIPLE_DECIMAL_SEPERATORS", U_MULTIPLE_DECIMAL_SEPARATORS},
    {"U_MULTIPLE_EXPONENTIAL_SYMBOLS", U_MULTIPLE_EXPONENTIAL_SYMBOLS},
    {"U_MALFORMED_EXPONENTIAL_PATTERN", U_MALFORMED_EXPONENTIAL_PATTERN},
    {"U_MULTIPLE_PERCENT_SYMBOLS", U_MULTIPLE_PERCENT_SYMBOLS},
    {"U_MULTIPLE_PERMILL_SYMBOLS", U_MULTIPLE_PERMILL_SYMBOLS},
    {"U_MULTIPLE_PAD_SPECIFIERS", U_MULTIPLE_PAD_SPECIFIERS},
    {"U_PATTERN_SYNTAX_ERROR", U_PATTERN_SYNTAX_ERROR},
    {"U_ILLEGAL_PAD_POSITION", U_ILLEGAL_PAD_POSITION},
    {"U_UNMATCHED_BRACES", U_UNMATCHED_BRACES},
    {"U_UNSUPPORTED_PROPERTY", U_UNSUPPORTED_PROPERTY},
    {"U_UNSUPPORTED_ATTRIBUTE", U_UNSUPPORTED_ATTRIBUTE},
    {"U_FMT_PARSE_ERROR_LIMIT", U_FMT_PARSE_ERROR_LIMIT},
    {"U_BRK_INTERNAL_ERROR", U_BRK_INTERNAL_ERROR},
    {"U_BRK_ERROR_START", U_BRK_ERROR_START},
    {"U_BRK_HEX_DIGITS_EXPECTED", U_BRK_HEX_DIGITS_EXPECTED},
    {"U_BRK_SEMICOLON_EXPECTED", U_BRK_SEMICOLON_EXPECTED},
    {"U_BRK_RULE_SYNTAX", U_BRK_RULE_SYNTAX},
    {"U_BRK_UNCLOSED_SET", U_BRK_UNCLOSED_SET},
    {"U_BRK_ASSIGN_ERROR", U_BRK_ASSIGN_ERROR},
    {"U_BRK_VARIABLE_REDFINITION", U_BRK_VARIABLE_REDFINITION},
    {"U_BRK_MISMATCHED_PAREN", U_BRK_MISMATCHED_PAREN},
    {"U_BRK_NEW_LINE_IN_QUOTED_STRING", U_BRK_NEW_LINE_IN_QUOTED_STRING},
    {"U_BRK_UNDEFINED_VARIABLE", U_BRK_UNDEFINED_VARIABLE},
    {"U_BRK_INIT_ERROR", U_BRK_INIT_ERROR},
    {"U_BRK_RULE_EMPTY_SET", U_BRK_RULE_EMPTY_SET},
    {"U_BRK_UNRECOGNIZED_OPTION", U_BRK_UNRECOGNIZED_OPTION},
    {"U_BRK_MALFORMED_RULE_TAG", U_BRK_MALFORMED_RULE_TAG},
    {"U_BRK_ERROR_LIMIT", U_BRK_ERROR_LIMIT},
    {"U_REGEX_INTERNAL_ERROR", U_REGEX_INTERNAL_ERROR},
    {"U_REGEX_ERROR_START", U_REGEX_ERROR_START},
    {"U_REGEX_RULE_SYNTAX", U_REGEX_RULE_SYNTAX},
    {"U_REGEX_INVALID_STATE", U_REGEX_INVALID_STATE},
    {"U_REGEX_BAD_ESCAPE_SEQUENCE", U_REGEX_BAD_ESCAPE_SEQUENCE},
    {"U_REGEX_PROPERTY_SYNTAX", U_REGEX_PROPERTY_SYNTAX},
    {"U_REGEX_UNIMPLEMENTED", U_REGEX_UNIMPLEMENTED},
    {"U_REGEX_MISMATCHED_PAREN", U_REGEX_MISMATCHED_PAREN},
    {"U_REGEX_NUMBER_TOO_BIG", U_REGEX_NUMBER_TOO_BIG},
    {"U_REGEX_BAD_INTERVAL", U_REGEX_BAD_INTERVAL},
    {"U_REGEX_MAX_LT_MIN", U_REGEX_MAX_LT_MIN},
    {"U_REGEX_INVALID_BACK_REF", U_REGEX_INVALID_BACK_REF},
    {"U_REGEX_INVALID_FLAG", U_REGEX_INVALID_FLAG},
    {"U_REGEX_LOOK_BEHIND_LIMIT", U_REGEX_LOOK_BEHIND_LIMIT},
    {"U_REGEX_SET_CONTAINS_STRING", U_REGEX_SET_CONTAINS_STRING},
    {"U_REGEX_ERROR_LIMIT", U_REGEX_ERROR_LIMIT},
    {"U_IDNA_PROHIBITED_ERROR", U_IDNA_PROHIBITED_ERROR},
    {"U_IDNA_ERROR_START", U_IDNA_ERROR_START},
    {"U_IDNA_UNASSIGNED_ERROR", U_IDNA_UNASSIGNED_ERROR},
    {"U_IDNA_CHECK_BIDI_ERROR", U_IDNA_CHECK_BIDI_ERROR},
    {"U_IDNA_STD3_ASCII_RULES_ERROR", U_IDNA_STD3_ASCII_RULES_ERROR},
    {"U_IDNA_ACE_PREFIX_ERROR", U_IDNA_ACE_PREFIX_ERROR},
    {"U_IDNA_VERIFICATION_ERROR", U_IDNA_VERIFICATION_ERROR},
    {"U_IDNA_LABEL_TOO_LONG_ERROR", U_IDNA_LABEL_TOO_LONG_ERROR},
    {"U_IDNA_ZERO_LENGTH_LABEL_ERROR", U_IDNA_ZERO_LENGTH_LABEL_ERROR},
    {"U_IDNA_DOMAIN_NAME_TOO_LONG_ERROR", U_IDNA_DOMAIN_NAME_TOO_LONG_ERROR},
    {"U_IDNA_ERROR_LIMIT", U_IDNA_ERROR_LIMIT},
    {"U_STRINGPREP_PROHIBITED_ERROR", U_STRINGPREP_PROHIBITED_ERROR},
    {"U_STRINGPREP_UNASSIGNED_ERROR", U_STRINGPREP_UNASSIGNED_ERROR},
    {"U_STRINGPREP_CHECK_BIDI_ERROR", U_STRINGPREP_CHECK_BIDI_ERROR},
    {"U_ERROR_LIMIT", U_ERROR_LIMIT},
};

int32_t zphp_icu_constant_count(void) { return (int32_t)(sizeof(zphp_icu_constants) / sizeof(*zphp_icu_constants)); }

const char *zphp_icu_constant_name(int32_t i) { return zphp_icu_constants[i].name; }
int64_t zphp_icu_constant_value(int32_t i) { return zphp_icu_constants[i].value; }

const char *zphp_u_error_name(int32_t code) { return u_errorName((UErrorCode)code); }

} // extern "C"
