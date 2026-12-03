// the ICU C functions php's intl locale/ and collator/ call, behind plain
// extern "C" names the Zig port links against. compiled here because
// libicu renames its symbols per version (uloc_getScript ->
// uloc_getScript_78) through macros only a C/C++ compiler applies

#include <unicode/ucol.h>
#include <unicode/uchar.h>
#include <unicode/uenum.h>
#include <unicode/uloc.h>
#include <unicode/ures.h>
#include <unicode/utypes.h>
#include <stdint.h>

extern "C" {

// ---------------------------------------------------------------- locales

// get_icu_value_internal's ICU calls: 0 script, 1 language, 2 country,
// 3 variant, 4 canonicalize
int32_t zphp_loc_get_tag(int32_t which, const char *loc, char *buf, int32_t cap, UErrorCode *status) {
    switch (which) {
    case 0: return uloc_getScript(loc, buf, cap, status);
    case 1: return uloc_getLanguage(loc, buf, cap, status);
    case 2: return uloc_getCountry(loc, buf, cap, status);
    case 3: return uloc_getVariant(loc, buf, cap, status);
    default: return uloc_canonicalize(loc, buf, cap, status);
    }
}

// get_icu_disp_value_src_php's: 0 language, 1 script, 2 region, 3 variant,
// 4 name
int32_t zphp_loc_get_display(int32_t which, const char *loc, const char *disp, UChar *buf, int32_t cap, UErrorCode *status) {
    switch (which) {
    case 0: return uloc_getDisplayLanguage(loc, disp, buf, cap, status);
    case 1: return uloc_getDisplayScript(loc, disp, buf, cap, status);
    case 2: return uloc_getDisplayCountry(loc, disp, buf, cap, status);
    case 3: return uloc_getDisplayVariant(loc, disp, buf, cap, status);
    default: return uloc_getDisplayName(loc, disp, buf, cap, status);
    }
}

int32_t zphp_loc_get_display_keyword(const char *kw, const char *disp, UChar *buf, int32_t cap, UErrorCode *status) {
    return uloc_getDisplayKeyword(kw, disp, buf, cap, status);
}

int32_t zphp_loc_get_display_keyword_value(const char *loc, const char *kw, const char *disp, UChar *buf, int32_t cap, UErrorCode *status) {
    return uloc_getDisplayKeywordValue(loc, kw, disp, buf, cap, status);
}

UEnumeration *zphp_loc_open_keywords(const char *loc, UErrorCode *status) { return uloc_openKeywords(loc, status); }

int32_t zphp_loc_get_keyword_value(const char *loc, const char *kw, char *buf, int32_t cap, UErrorCode *status) {
    return uloc_getKeywordValue(loc, kw, buf, cap, status);
}

const char *zphp_uenum_next(UEnumeration *e, int32_t *len, UErrorCode *status) { return uenum_next(e, len, status); }
void zphp_uenum_close(UEnumeration *e) { uenum_close(e); }

UEnumeration *zphp_ures_open_available_locales(UErrorCode *status) { return ures_openAvailableLocales(nullptr, status); }

int32_t zphp_loc_accept_language_from_http(char *buf, int32_t cap, int32_t *out_result, const char *http, UEnumeration *available, UErrorCode *status) {
    UAcceptResult r = ULOC_ACCEPT_FAILED;
    int32_t len = uloc_acceptLanguageFromHTTP(buf, cap, &r, http, available, status);
    *out_result = (int32_t)r;
    return len;
}

int32_t zphp_loc_accept_failed(void) { return ULOC_ACCEPT_FAILED; }

int32_t zphp_loc_is_right_to_left(const char *loc) { return uloc_isRightToLeft(loc); }

int32_t zphp_loc_add_likely_subtags(const char *loc, char *buf, int32_t cap, UErrorCode *status) {
    return uloc_addLikelySubtags(loc, buf, cap, status);
}

int32_t zphp_loc_minimize_subtags(const char *loc, char *buf, int32_t cap, UErrorCode *status) {
    return uloc_minimizeSubtags(loc, buf, cap, status);
}

// ---------------------------------------------------------------- collators

UCollator *zphp_coll_open(const char *loc, UErrorCode *status) { return ucol_open(loc, status); }
void zphp_coll_close(UCollator *c) { ucol_close(c); }

int32_t zphp_coll_get_attribute(const UCollator *c, int32_t attr, UErrorCode *status) {
    return ucol_getAttribute(c, (UColAttribute)attr, status);
}

void zphp_coll_set_attribute(UCollator *c, int32_t attr, int32_t value, UErrorCode *status) {
    ucol_setAttribute(c, (UColAttribute)attr, (UColAttributeValue)value, status);
}

int32_t zphp_coll_get_strength(const UCollator *c) { return ucol_getStrength(c); }
void zphp_coll_set_strength(UCollator *c, int32_t strength) { ucol_setStrength(c, (UColAttributeValue)strength); }

const char *zphp_coll_get_locale_by_type(const UCollator *c, int32_t type, UErrorCode *status) {
    return ucol_getLocaleByType(c, (ULocDataLocaleType)type, status);
}

int32_t zphp_coll_strcoll(const UCollator *c, const UChar *a, int32_t alen, const UChar *b, int32_t blen) {
    return ucol_strcoll(c, a, alen, b, blen);
}

int32_t zphp_coll_get_sort_key(const UCollator *c, const UChar *s, int32_t len, uint8_t *buf, int32_t cap) {
    return ucol_getSortKey(c, s, len, buf, cap);
}

int32_t zphp_coll_isspace(int32_t c) { return u_isspace(c); }

} // extern "C"
