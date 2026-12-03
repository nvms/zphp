/*
 * the ICU C api behind php's converter/, breakiterator/, transliterator/,
 * resourcebundle/, spoofchecker/, grapheme/, idn/ and normalizer/, plus
 * php's intl_icu_compat.c. compiled as C so libicu's per-version renames
 * (ucnv_open -> ucnv_open_78) apply; the zig port calls the unversioned
 * zphp_icu_* names. none of it touches ICU's C++ templates, so it links
 * against every platform's ICU build
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <unicode/utypes.h>
#include <unicode/uvernum.h>
#include <unicode/ubidi.h>
#include <unicode/ubrk.h>
#include <unicode/ucnv.h>
#include <unicode/ucnv_err.h>
#include <unicode/ucol.h>
#include <unicode/uenum.h>
#include <unicode/uidna.h>
#include <unicode/unorm2.h>
#include <unicode/ures.h>
#include <unicode/usearch.h>
#include <unicode/uset.h>
#include <unicode/uspoof.h>
#include <unicode/ustring.h>
#include <unicode/utext.h>
#include <unicode/utrans.h>

/* ----- class constants that come from ICU's headers ----- */

struct zphp_icu_class_constant {
    const char *cls;
    const char *name;
    int64_t value;
};

static const struct zphp_icu_class_constant zphp_icu_class_constants[] = {
    {"IntlBreakIterator", "DONE", UBRK_DONE},
    {"IntlBreakIterator", "WORD_NONE", UBRK_WORD_NONE},
    {"IntlBreakIterator", "WORD_NONE_LIMIT", UBRK_WORD_NONE_LIMIT},
    {"IntlBreakIterator", "WORD_NUMBER", UBRK_WORD_NUMBER},
    {"IntlBreakIterator", "WORD_NUMBER_LIMIT", UBRK_WORD_NUMBER_LIMIT},
    {"IntlBreakIterator", "WORD_LETTER", UBRK_WORD_LETTER},
    {"IntlBreakIterator", "WORD_LETTER_LIMIT", UBRK_WORD_LETTER_LIMIT},
    {"IntlBreakIterator", "WORD_KANA", UBRK_WORD_KANA},
    {"IntlBreakIterator", "WORD_KANA_LIMIT", UBRK_WORD_KANA_LIMIT},
    {"IntlBreakIterator", "WORD_IDEO", UBRK_WORD_IDEO},
    {"IntlBreakIterator", "WORD_IDEO_LIMIT", UBRK_WORD_IDEO_LIMIT},
    {"IntlBreakIterator", "LINE_SOFT", UBRK_LINE_SOFT},
    {"IntlBreakIterator", "LINE_SOFT_LIMIT", UBRK_LINE_SOFT_LIMIT},
    {"IntlBreakIterator", "LINE_HARD", UBRK_LINE_HARD},
    {"IntlBreakIterator", "LINE_HARD_LIMIT", UBRK_LINE_HARD_LIMIT},
    {"IntlBreakIterator", "SENTENCE_TERM", UBRK_SENTENCE_TERM},
    {"IntlBreakIterator", "SENTENCE_TERM_LIMIT", UBRK_SENTENCE_TERM_LIMIT},
    {"IntlBreakIterator", "SENTENCE_SEP", UBRK_SENTENCE_SEP},
    {"IntlBreakIterator", "SENTENCE_SEP_LIMIT", UBRK_SENTENCE_SEP_LIMIT},

    {"UConverter", "REASON_UNASSIGNED", UCNV_UNASSIGNED},
    {"UConverter", "REASON_ILLEGAL", UCNV_ILLEGAL},
    {"UConverter", "REASON_IRREGULAR", UCNV_IRREGULAR},
    {"UConverter", "REASON_RESET", UCNV_RESET},
    {"UConverter", "REASON_CLOSE", UCNV_CLOSE},
    {"UConverter", "REASON_CLONE", UCNV_CLONE},
    {"UConverter", "UNSUPPORTED_CONVERTER", UCNV_UNSUPPORTED_CONVERTER},
    {"UConverter", "SBCS", UCNV_SBCS},
    {"UConverter", "DBCS", UCNV_DBCS},
    {"UConverter", "MBCS", UCNV_MBCS},
    {"UConverter", "LATIN_1", UCNV_LATIN_1},
    {"UConverter", "UTF8", UCNV_UTF8},
    {"UConverter", "UTF16_BigEndian", UCNV_UTF16_BigEndian},
    {"UConverter", "UTF16_LittleEndian", UCNV_UTF16_LittleEndian},
    {"UConverter", "UTF32_BigEndian", UCNV_UTF32_BigEndian},
    {"UConverter", "UTF32_LittleEndian", UCNV_UTF32_LittleEndian},
    {"UConverter", "EBCDIC_STATEFUL", UCNV_EBCDIC_STATEFUL},
    {"UConverter", "ISO_2022", UCNV_ISO_2022},
    {"UConverter", "LMBCS_1", UCNV_LMBCS_1},
    {"UConverter", "LMBCS_2", UCNV_LMBCS_2},
    {"UConverter", "LMBCS_3", UCNV_LMBCS_3},
    {"UConverter", "LMBCS_4", UCNV_LMBCS_4},
    {"UConverter", "LMBCS_5", UCNV_LMBCS_5},
    {"UConverter", "LMBCS_6", UCNV_LMBCS_6},
    {"UConverter", "LMBCS_8", UCNV_LMBCS_8},
    {"UConverter", "LMBCS_11", UCNV_LMBCS_11},
    {"UConverter", "LMBCS_16", UCNV_LMBCS_16},
    {"UConverter", "LMBCS_17", UCNV_LMBCS_17},
    {"UConverter", "LMBCS_18", UCNV_LMBCS_18},
    {"UConverter", "LMBCS_19", UCNV_LMBCS_19},
    {"UConverter", "LMBCS_LAST", UCNV_LMBCS_LAST},
    {"UConverter", "HZ", UCNV_HZ},
    {"UConverter", "SCSU", UCNV_SCSU},
    {"UConverter", "ISCII", UCNV_ISCII},
    {"UConverter", "US_ASCII", UCNV_US_ASCII},
    {"UConverter", "UTF7", UCNV_UTF7},
    {"UConverter", "BOCU1", UCNV_BOCU1},
    {"UConverter", "UTF16", UCNV_UTF16},
    {"UConverter", "UTF32", UCNV_UTF32},
    {"UConverter", "CESU8", UCNV_CESU8},
    {"UConverter", "IMAP_MAILBOX", UCNV_IMAP_MAILBOX},

    {"Spoofchecker", "SINGLE_SCRIPT_CONFUSABLE", USPOOF_SINGLE_SCRIPT_CONFUSABLE},
    {"Spoofchecker", "MIXED_SCRIPT_CONFUSABLE", USPOOF_MIXED_SCRIPT_CONFUSABLE},
    {"Spoofchecker", "WHOLE_SCRIPT_CONFUSABLE", USPOOF_WHOLE_SCRIPT_CONFUSABLE},
    {"Spoofchecker", "ANY_CASE", USPOOF_ANY_CASE},
    {"Spoofchecker", "SINGLE_SCRIPT", USPOOF_SINGLE_SCRIPT},
    {"Spoofchecker", "INVISIBLE", USPOOF_INVISIBLE},
    {"Spoofchecker", "CHAR_LIMIT", USPOOF_CHAR_LIMIT},
    {"Spoofchecker", "ASCII", USPOOF_ASCII},
    {"Spoofchecker", "HIGHLY_RESTRICTIVE", USPOOF_HIGHLY_RESTRICTIVE},
    {"Spoofchecker", "MODERATELY_RESTRICTIVE", USPOOF_MODERATELY_RESTRICTIVE},
    {"Spoofchecker", "MINIMALLY_RESTRICTIVE", USPOOF_MINIMALLY_RESTRICTIVE},
    {"Spoofchecker", "UNRESTRICTIVE", USPOOF_UNRESTRICTIVE},
    {"Spoofchecker", "SINGLE_SCRIPT_RESTRICTIVE", USPOOF_SINGLE_SCRIPT_RESTRICTIVE},
    {"Spoofchecker", "MIXED_NUMBERS", USPOOF_MIXED_NUMBERS},
#if U_ICU_VERSION_MAJOR_NUM >= 62
    {"Spoofchecker", "HIDDEN_OVERLAY", USPOOF_HIDDEN_OVERLAY},
#endif
    {"Spoofchecker", "IGNORE_SPACE", USET_IGNORE_SPACE},
    {"Spoofchecker", "CASE_INSENSITIVE", USET_CASE_INSENSITIVE},
    {"Spoofchecker", "ADD_CASE_MAPPINGS", USET_ADD_CASE_MAPPINGS},
#if U_ICU_VERSION_MAJOR_NUM >= 73
    {"Spoofchecker", "SIMPLE_CASE_INSENSITIVE", USET_SIMPLE_CASE_INSENSITIVE},
#endif
#if U_ICU_VERSION_MAJOR_NUM >= 74
    {"Spoofchecker", "LTR", UBIDI_LTR},
    {"Spoofchecker", "RTL", UBIDI_RTL},
#endif
};

int32_t zphp_icu_class_constant_count(void) {
    return (int32_t)(sizeof(zphp_icu_class_constants) / sizeof(*zphp_icu_class_constants));
}

void zphp_icu_class_constant(int32_t i, const char **cls, const char **name, int64_t *value) {
    *cls = zphp_icu_class_constants[i].cls;
    *name = zphp_icu_class_constants[i].name;
    *value = zphp_icu_class_constants[i].value;
}

/* ----- enumerations ----- */

int32_t zphp_icu_uenum_count(UEnumeration *e, UErrorCode *status) { return uenum_count(e, status); }
const char *zphp_icu_uenum_next(UEnumeration *e, int32_t *len, UErrorCode *status) { return uenum_next(e, len, status); }
const UChar *zphp_icu_uenum_unext(UEnumeration *e, int32_t *len, UErrorCode *status) { return uenum_unext(e, len, status); }
void zphp_icu_uenum_reset(UEnumeration *e, UErrorCode *status) { uenum_reset(e, status); }
void zphp_icu_uenum_close(UEnumeration *e) { uenum_close(e); }

/* ----- converter ----- */

UConverter *zphp_icu_ucnv_open(const char *name, UErrorCode *status) { return ucnv_open(name, status); }
void zphp_icu_ucnv_close(UConverter *cnv) { ucnv_close(cnv); }
const char *zphp_icu_ucnv_getName(const UConverter *cnv, UErrorCode *status) { return ucnv_getName(cnv, status); }
int32_t zphp_icu_ucnv_getType(const UConverter *cnv) { return (int32_t)ucnv_getType(cnv); }
void zphp_icu_ucnv_setSubstChars(UConverter *cnv, const char *chars, int8_t len, UErrorCode *status) { ucnv_setSubstChars(cnv, chars, len, status); }
void zphp_icu_ucnv_getSubstChars(const UConverter *cnv, char *chars, int8_t *len, UErrorCode *status) { ucnv_getSubstChars(cnv, chars, len, status); }
int32_t zphp_icu_ucnv_toUChars(UConverter *cnv, UChar *dest, int32_t cap, const char *src, int32_t len, UErrorCode *status) {
    return ucnv_toUChars(cnv, dest, cap, src, len, status);
}
int32_t zphp_icu_ucnv_fromUChars(UConverter *cnv, char *dest, int32_t cap, const UChar *src, int32_t len, UErrorCode *status) {
    return ucnv_fromUChars(cnv, dest, cap, src, len, status);
}
int32_t zphp_icu_ucnv_countAvailable(void) { return ucnv_countAvailable(); }
const char *zphp_icu_ucnv_getAvailableName(int32_t i) { return ucnv_getAvailableName(i); }
uint16_t zphp_icu_ucnv_countAliases(const char *alias, UErrorCode *status) { return ucnv_countAliases(alias, status); }
const char *zphp_icu_ucnv_getAlias(const char *alias, uint16_t i, UErrorCode *status) { return ucnv_getAlias(alias, i, status); }
uint16_t zphp_icu_ucnv_countStandards(void) { return ucnv_countStandards(); }
const char *zphp_icu_ucnv_getStandard(uint16_t i, UErrorCode *status) { return ucnv_getStandard(i, status); }
void zphp_icu_ucnv_setToUCallBack(UConverter *cnv, void *fn, const void *context, UErrorCode *status) {
    ucnv_setToUCallBack(cnv, (UConverterToUCallback)fn, context, NULL, NULL, status);
}
void zphp_icu_ucnv_setFromUCallBack(UConverter *cnv, void *fn, const void *context, UErrorCode *status) {
    ucnv_setFromUCallBack(cnv, (UConverterFromUCallback)fn, context, NULL, NULL, status);
}

/* intl_icu_compat_ucnv_clone */
UConverter *zphp_icu_ucnv_clone(const UConverter *cnv, UErrorCode *status) {
#if U_ICU_VERSION_MAJOR_NUM >= 71
    return ucnv_clone(cnv, status);
#else
    return ucnv_safeClone(cnv, NULL, NULL, status);
#endif
}

/* ----- break iterators and UText ----- */

UBreakIterator *zphp_icu_ubrk_open(int32_t type, const char *locale, UErrorCode *status) {
    return ubrk_open((UBreakIteratorType)type, locale, NULL, 0, status);
}
UBreakIterator *zphp_icu_ubrk_openRules(const UChar *rules, int32_t len, UParseError *pe, UErrorCode *status) {
    return ubrk_openRules(rules, len, NULL, 0, pe, status);
}
UBreakIterator *zphp_icu_ubrk_openBinaryRules(const uint8_t *rules, int32_t len, UErrorCode *status) {
    return ubrk_openBinaryRules(rules, len, NULL, 0, status);
}
int32_t zphp_icu_ubrk_getBinaryRules(UBreakIterator *bi, uint8_t *buf, int32_t cap, UErrorCode *status) {
    return ubrk_getBinaryRules(bi, buf, cap, status);
}
void zphp_icu_ubrk_close(UBreakIterator *bi) { ubrk_close(bi); }

/* intl_icu_compat_ubrk_clone */
UBreakIterator *zphp_icu_ubrk_clone(const UBreakIterator *bi, UErrorCode *status) {
#if U_ICU_VERSION_MAJOR_NUM >= 69
    return ubrk_clone(bi, status);
#else
    return ubrk_safeClone(bi, NULL, NULL, status);
#endif
}

void zphp_icu_ubrk_setText(UBreakIterator *bi, const UChar *text, int32_t len, UErrorCode *status) { ubrk_setText(bi, text, len, status); }
void zphp_icu_ubrk_setUText(UBreakIterator *bi, UText *ut, UErrorCode *status) { ubrk_setUText(bi, ut, status); }
int32_t zphp_icu_ubrk_first(UBreakIterator *bi) { return ubrk_first(bi); }
int32_t zphp_icu_ubrk_last(UBreakIterator *bi) { return ubrk_last(bi); }
int32_t zphp_icu_ubrk_next(UBreakIterator *bi) { return ubrk_next(bi); }
int32_t zphp_icu_ubrk_previous(UBreakIterator *bi) { return ubrk_previous(bi); }
int32_t zphp_icu_ubrk_current(const UBreakIterator *bi) { return ubrk_current(bi); }
int32_t zphp_icu_ubrk_following(UBreakIterator *bi, int32_t offset) { return ubrk_following(bi, offset); }
int32_t zphp_icu_ubrk_preceding(UBreakIterator *bi, int32_t offset) { return ubrk_preceding(bi, offset); }
UBool zphp_icu_ubrk_isBoundary(UBreakIterator *bi, int32_t offset) { return ubrk_isBoundary(bi, offset); }
int32_t zphp_icu_ubrk_getRuleStatus(UBreakIterator *bi) { return ubrk_getRuleStatus(bi); }
int32_t zphp_icu_ubrk_getRuleStatusVec(UBreakIterator *bi, int32_t *buf, int32_t cap, UErrorCode *status) {
    return ubrk_getRuleStatusVec(bi, buf, cap, status);
}
const char *zphp_icu_ubrk_getLocaleByType(const UBreakIterator *bi, int32_t type, UErrorCode *status) {
    return ubrk_getLocaleByType(bi, (ULocDataLocaleType)type, status);
}

UText *zphp_icu_utext_openUTF8(const char *s, int64_t len, UErrorCode *status) { return utext_openUTF8(NULL, s, len, status); }
void zphp_icu_utext_close(UText *ut) { utext_close(ut); }

/* ----- string search (grapheme_strpos and friends) ----- */

UStringSearch *zphp_icu_usearch_open(const UChar *pattern, int32_t plen, const UChar *text, int32_t tlen, const char *locale, UBreakIterator *bi, UErrorCode *status) {
    return usearch_open(pattern, plen, text, tlen, locale, bi, status);
}
void zphp_icu_usearch_close(UStringSearch *s) { usearch_close(s); }
/* the search's collator at secondary strength, then the search reset, as
 * php's case-insensitive searches do */
void zphp_icu_usearch_ignore_case(UStringSearch *s, UErrorCode *status) {
    UCollator *coll = usearch_getCollator(s);
    ucol_setAttribute(coll, UCOL_STRENGTH, UCOL_SECONDARY, status);
    if (U_FAILURE(*status)) return;
    usearch_reset(s);
}
void zphp_icu_usearch_setOffset(UStringSearch *s, int32_t pos, UErrorCode *status) { usearch_setOffset(s, pos, status); }
int32_t zphp_icu_usearch_next(UStringSearch *s, UErrorCode *status) { return usearch_next(s, status); }
int32_t zphp_icu_usearch_last(UStringSearch *s, UErrorCode *status) { return usearch_last(s, status); }
int32_t zphp_icu_u_countChar32(const UChar *s, int32_t len) { return u_countChar32(s, len); }

UCollator *zphp_icu_ucol_open(const char *locale, UErrorCode *status) { return ucol_open(locale, status); }
void zphp_icu_ucol_close(UCollator *c) { ucol_close(c); }
int32_t zphp_icu_ucol_strcoll(const UCollator *c, const UChar *a, int32_t alen, const UChar *b, int32_t blen) {
    return (int32_t)ucol_strcoll(c, a, alen, b, blen);
}

/* ----- transliterator ----- */

UTransliterator *zphp_icu_utrans_openU(const UChar *id, int32_t idlen, int32_t dir, const UChar *rules, int32_t rlen, UParseError *pe, UErrorCode *status) {
    return utrans_openU(id, idlen, (UTransDirection)dir, rules, rlen, pe, status);
}
UTransliterator *zphp_icu_utrans_openInverse(const UTransliterator *t, UErrorCode *status) { return utrans_openInverse(t, status); }
UTransliterator *zphp_icu_utrans_clone(const UTransliterator *t, UErrorCode *status) { return utrans_clone(t, status); }
void zphp_icu_utrans_close(UTransliterator *t) { utrans_close(t); }
const UChar *zphp_icu_utrans_getUnicodeID(const UTransliterator *t, int32_t *len) { return utrans_getUnicodeID(t, len); }
UEnumeration *zphp_icu_utrans_openIDs(UErrorCode *status) { return utrans_openIDs(status); }
void zphp_icu_utrans_transUChars(const UTransliterator *t, UChar *text, int32_t *len, int32_t cap, int32_t start, int32_t *limit, UErrorCode *status) {
    utrans_transUChars(t, text, len, cap, start, limit, status);
}

/* ----- resource bundles ----- */

UResourceBundle *zphp_icu_ures_open(const char *path, const char *locale, UErrorCode *status) { return ures_open(path, locale, status); }
UResourceBundle *zphp_icu_ures_openDirect(const char *path, const char *locale, UErrorCode *status) { return ures_openDirect(path, locale, status); }
void zphp_icu_ures_close(UResourceBundle *rb) { ures_close(rb); }
UResourceBundle *zphp_icu_ures_getByKey(const UResourceBundle *rb, const char *key, UResourceBundle *fill, UErrorCode *status) {
    return ures_getByKey(rb, key, fill, status);
}
UResourceBundle *zphp_icu_ures_getByIndex(const UResourceBundle *rb, int32_t i, UResourceBundle *fill, UErrorCode *status) {
    return ures_getByIndex(rb, i, fill, status);
}
int32_t zphp_icu_ures_getType(const UResourceBundle *rb) { return (int32_t)ures_getType(rb); }
int32_t zphp_icu_ures_getSize(const UResourceBundle *rb) { return ures_getSize(rb); }
const char *zphp_icu_ures_getKey(const UResourceBundle *rb) { return ures_getKey(rb); }
const UChar *zphp_icu_ures_getString(const UResourceBundle *rb, int32_t *len, UErrorCode *status) { return ures_getString(rb, len, status); }
const uint8_t *zphp_icu_ures_getBinary(const UResourceBundle *rb, int32_t *len, UErrorCode *status) { return ures_getBinary(rb, len, status); }
int32_t zphp_icu_ures_getInt(const UResourceBundle *rb, UErrorCode *status) { return ures_getInt(rb, status); }
const int32_t *zphp_icu_ures_getIntVector(const UResourceBundle *rb, int32_t *len, UErrorCode *status) { return ures_getIntVector(rb, len, status); }
const char *zphp_icu_ures_getLocaleByType(const UResourceBundle *rb, int32_t type, UErrorCode *status) {
    return ures_getLocaleByType(rb, (ULocDataLocaleType)type, status);
}
UEnumeration *zphp_icu_ures_openAvailableLocales(const char *path, UErrorCode *status) { return ures_openAvailableLocales(path, status); }

/* ----- spoof checker (and intl_icu_compat.c's uspoof parts) ----- */

USpoofChecker *zphp_icu_uspoof_open(UErrorCode *status) { return uspoof_open(status); }
void zphp_icu_uspoof_close(USpoofChecker *sc) { uspoof_close(sc); }
USpoofChecker *zphp_icu_uspoof_clone(const USpoofChecker *sc, UErrorCode *status) { return uspoof_clone(sc, status); }

/* intl_icu_compat_uspoof_init_checker: ICU 58 dropped the whole- and
 * mixed-script checks for TR39 restriction levels; the default stays highly
 * restrictive, with the extended check result uspoof_check2 fills */
USpoofCheckResult *zphp_icu_uspoof_init_checker(USpoofChecker *sc, UErrorCode *status) {
    uspoof_setRestrictionLevel(sc, USPOOF_HIGHLY_RESTRICTIVE);
    return uspoof_openCheckResult(status);
}
void zphp_icu_uspoof_closeCheckResult(USpoofCheckResult *r) {
    if (r) uspoof_closeCheckResult(r);
}
int32_t zphp_icu_uspoof_check2UTF8(const USpoofChecker *sc, const char *text, int32_t len, USpoofCheckResult *r, UErrorCode *status) {
    return uspoof_check2UTF8(sc, text, len, r, status);
}
int32_t zphp_icu_uspoof_getCheckResultChecks(const USpoofCheckResult *r, UErrorCode *status) { return uspoof_getCheckResultChecks(r, status); }
int32_t zphp_icu_uspoof_areConfusableUTF8(const USpoofChecker *sc, const char *a, int32_t alen, const char *b, int32_t blen, UErrorCode *status) {
    return uspoof_areConfusableUTF8(sc, a, alen, b, blen, status);
}
void zphp_icu_uspoof_setAllowedLocales(USpoofChecker *sc, const char *locales, UErrorCode *status) { uspoof_setAllowedLocales(sc, locales, status); }
void zphp_icu_uspoof_setChecks(USpoofChecker *sc, int32_t checks, UErrorCode *status) { uspoof_setChecks(sc, checks, status); }
void zphp_icu_uspoof_setRestrictionLevel(USpoofChecker *sc, int32_t level) { uspoof_setRestrictionLevel(sc, (URestrictionLevel)level); }
int32_t zphp_icu_uspoof_getSkeletonUTF8(const USpoofChecker *sc, const char *s, int32_t len, char *dest, int32_t cap, UErrorCode *status) {
    return uspoof_getSkeletonUTF8(sc, 0, s, len, dest, cap, status);
}
int32_t zphp_icu_uspoof_getBidiSkeletonUTF8(const USpoofChecker *sc, int32_t direction, const char *s, int32_t len, char *dest, int32_t cap, UErrorCode *status) {
#if U_ICU_VERSION_MAJOR_NUM >= 74
    return uspoof_getBidiSkeletonUTF8(sc, (UBiDiDirection)direction, s, len, dest, cap, status);
#else
    (void)sc; (void)direction; (void)s; (void)len; (void)dest; (void)cap;
    *status = U_UNSUPPORTED_ERROR;
    return 0;
#endif
}
int32_t zphp_icu_uspoof_areBidiConfusableUTF8(const USpoofChecker *sc, int32_t direction, const char *a, int32_t alen, const char *b, int32_t blen, UErrorCode *status) {
#if U_ICU_VERSION_MAJOR_NUM >= 74
    return (int32_t)uspoof_areBidiConfusableUTF8(sc, (UBiDiDirection)direction, a, alen, b, blen, status);
#else
    (void)sc; (void)direction; (void)a; (void)alen; (void)b; (void)blen;
    *status = U_UNSUPPORTED_ERROR;
    return 0;
#endif
}
int32_t zphp_icu_has_bidi_spoof(void) { return U_ICU_VERSION_MAJOR_NUM >= 74; }

/* intl_icu_compat_uspoof_is_allowed_chars_pattern_option */
UBool zphp_icu_uspoof_is_allowed_chars_pattern_option(int64_t option) {
    return option == 0
        || option == USET_IGNORE_SPACE
#if U_ICU_VERSION_MAJOR_NUM >= 73
        || option == (USET_IGNORE_SPACE | USET_SIMPLE_CASE_INSENSITIVE)
#endif
        || option == (USET_IGNORE_SPACE | USET_CASE_INSENSITIVE)
        || option == (USET_IGNORE_SPACE | USET_ADD_CASE_MAPPINGS);
}
const char *zphp_icu_uspoof_allowed_chars_pattern_option_error_message(void) {
#if U_ICU_VERSION_MAJOR_NUM >= 73
    return "must be a valid pattern option, 0 or (SpoofChecker::IGNORE_SPACE|(<none> or SpoofChecker::CASE_INSENSITIVE or SpoofChecker::ADD_CASE_MAPPINGS or SpoofChecker::SIMPLE_CASE_INSENSITIVE))";
#else
    return "must be a valid pattern option, 0 or (SpoofChecker::IGNORE_SPACE|(<none> or SpoofChecker::CASE_INSENSITIVE or SpoofChecker::ADD_CASE_MAPPINGS))";
#endif
}

/* setAllowedChars' set: the pattern applied, compacted and handed to the
 * checker. returns 1 when the pattern failed to apply (status says why) */
int32_t zphp_icu_uspoof_set_allowed_pattern(USpoofChecker *sc, const UChar *pattern, int32_t len, uint32_t options, UErrorCode *status) {
    USet *set = uset_openEmpty();
    uset_applyPattern(set, pattern, len, options, status);
    if (U_FAILURE(*status)) {
        uset_close(set);
        return 1;
    }
    uset_compact(set);
    uspoof_setAllowedChars(sc, set, status);
    uset_close(set);
    return 0;
}

/* ----- normalizer ----- */

const UNormalizer2 *zphp_icu_unorm2_instance(int32_t which, UErrorCode *status) {
    switch (which) {
        case 0: return unorm2_getNFCInstance(status);
        case 1: return unorm2_getNFDInstance(status);
        case 2: return unorm2_getNFKCInstance(status);
        case 3: return unorm2_getNFKDInstance(status);
        case 4: return unorm2_getNFKCCasefoldInstance(status);
    }
    *status = U_ILLEGAL_ARGUMENT_ERROR;
    return NULL;
}
int32_t zphp_icu_unorm2_normalize(const UNormalizer2 *n, const UChar *src, int32_t len, UChar *dest, int32_t cap, UErrorCode *status) {
    return unorm2_normalize(n, src, len, dest, cap, status);
}
UBool zphp_icu_unorm2_isNormalized(const UNormalizer2 *n, const UChar *src, int32_t len, UErrorCode *status) {
    return unorm2_isNormalized(n, src, len, status);
}
int32_t zphp_icu_unorm2_getRawDecomposition(const UNormalizer2 *n, int32_t c, UChar *dest, int32_t cap, UErrorCode *status) {
    return unorm2_getRawDecomposition(n, c, dest, cap, status);
}

/* ----- idna ----- */

UIDNA *zphp_icu_uidna_openUTS46(uint32_t options, UErrorCode *status) { return uidna_openUTS46(options, status); }
void zphp_icu_uidna_close(UIDNA *idna) { uidna_close(idna); }
/* nameToASCII_UTF8 / nameToUnicodeUTF8 with the UIDNAInfo fields php reads */
int32_t zphp_icu_uidna_name_utf8(const UIDNA *idna, int32_t to_ascii, const char *name, int32_t len, char *dest, int32_t cap, int32_t *is_transitional_different, uint32_t *errors, UErrorCode *status) {
    UIDNAInfo info = UIDNA_INFO_INITIALIZER;
    int32_t n = to_ascii
        ? uidna_nameToASCII_UTF8(idna, name, len, dest, cap, &info, status)
        : uidna_nameToUnicodeUTF8(idna, name, len, dest, cap, &info, status);
    *is_transitional_different = info.isTransitionalDifferent;
    *errors = info.errors;
    return n;
}
