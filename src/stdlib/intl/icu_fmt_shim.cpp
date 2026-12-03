// the parts of ICU php's intl formatter/, msgformat/, listformatter/ and
// rangeformatter/ call, behind plain extern "C" functions the Zig port
// calls. objects cross as opaque pointers; strings come back as a heap
// UnicodeString (zphp_ustr_* in icu_date_shim.cpp) the caller frees

#include <unicode/compactdecimalformat.h>
#include <unicode/curramt.h>
#include <unicode/datefmt.h>
#include <unicode/dcfmtsym.h>
#include <unicode/decimfmt.h>
#include <unicode/fmtable.h>
#include <unicode/listformatter.h>
#include <unicode/locid.h>
#include <unicode/messagepattern.h>
#include <unicode/msgfmt.h>
#include <unicode/uformattedvalue.h>
#include <unicode/unumberrangeformatter.h>
#include <unicode/numfmt.h>
#include <unicode/parsepos.h>
#include <unicode/rbnf.h>
#include <unicode/smpdtfmt.h>
#include <unicode/timezone.h>
#include <unicode/umsg.h>
#include <unicode/unistr.h>
#include <unicode/unum.h>
#include <unicode/utypes.h>
#include <locale.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <memory>
#include <vector>

U_NAMESPACE_BEGIN
// ICU makes MessageFormatAdapter a friend of MessageFormat as a backdoor to
// its private members; php's msgformat_helpers.cpp uses it the same way
class MessageFormatAdapter {
public:
    static const Formattable::Type *zphpGetArgTypeList(const MessageFormat &m, int32_t &count) {
        return m.getArgTypeList(count);
    }
    static const MessagePattern &zphpGetMessagePattern(const MessageFormat &m) { return m.msgPattern; }
};
U_NAMESPACE_END

using icu::CurrencyAmount;
using icu::DateFormat;
using icu::Formattable;
using icu::ListFormatter;
using icu::Locale;
using icu::MessageFormat;
using icu::MessageFormatAdapter;
using icu::MessagePattern;
using icu::NumberFormat;
using icu::ParsePosition;
using icu::TimeZone;
using icu::UnicodeString;

typedef UnicodeString zphp_ustr;

extern "C" {

// ---------------------------------------------------------------- number formats

// numfmt_ctor's switch over the style
NumberFormat *zphp_numfmt_create(const char *locale, int32_t style, const UChar *pattern, int32_t pattern_len, UErrorCode *status) {
    UnicodeString upattern;
    if (pattern != nullptr) upattern = UnicodeString(pattern, pattern_len);
    Locale loc(locale);
    NumberFormat *nf = nullptr;
    switch (style) {
    case UNUM_PATTERN_DECIMAL: {
        icu::DecimalFormatSymbols *syms = new icu::DecimalFormatSymbols(loc, *status);
        if (U_FAILURE(*status)) {
            delete syms;
            break;
        }
        nf = new icu::DecimalFormat(upattern, syms, *status);
        if (nf == nullptr) delete syms;
        break;
    }
    case UNUM_PATTERN_RULEBASED: {
        UParseError parseError;
        nf = new icu::RuleBasedNumberFormat(upattern, loc, parseError, *status);
        break;
    }
    case UNUM_SPELLOUT:
        nf = new icu::RuleBasedNumberFormat(icu::URBNF_SPELLOUT, loc, *status);
        break;
    case UNUM_ORDINAL:
        nf = new icu::RuleBasedNumberFormat(icu::URBNF_ORDINAL, loc, *status);
        break;
    case UNUM_DURATION:
        nf = new icu::RuleBasedNumberFormat(icu::URBNF_DURATION, loc, *status);
        break;
    case UNUM_NUMBERING_SYSTEM: {
        UErrorCode localErr = U_ZERO_ERROR;
        int32_t keywordLength = loc.getKeywordValue("numbers", nullptr, 0, localErr);
        if (keywordLength > 0) {
            nf = NumberFormat::createInstance(loc, UNUM_DEFAULT, *status);
        } else {
            nf = new icu::RuleBasedNumberFormat(icu::URBNF_NUMBERING_SYSTEM, loc, *status);
        }
        break;
    }
    case UNUM_DECIMAL_COMPACT_SHORT:
        nf = icu::CompactDecimalFormat::createInstance(loc, UNUM_SHORT, *status);
        break;
    case UNUM_DECIMAL_COMPACT_LONG:
        nf = icu::CompactDecimalFormat::createInstance(loc, UNUM_LONG, *status);
        break;
    default:
        nf = NumberFormat::createInstance(loc, (UNumberFormatStyle)style, *status);
        break;
    }
    return nf;
}

NumberFormat *zphp_numfmt_clone(const NumberFormat *nf) { return nf->clone(); }
void zphp_numfmt_delete(NumberFormat *nf) { delete nf; }

#define UNUM(nf) reinterpret_cast<UNumberFormat *>(nf)
#define CUNUM(nf) reinterpret_cast<const UNumberFormat *>(nf)

int32_t zphp_numfmt_get_attribute(const NumberFormat *nf, int32_t attr) {
    return unum_getAttribute(CUNUM(nf), (UNumberFormatAttribute)attr);
}

double zphp_numfmt_get_double_attribute(const NumberFormat *nf, int32_t attr) {
    return unum_getDoubleAttribute(CUNUM(nf), (UNumberFormatAttribute)attr);
}

void zphp_numfmt_set_attribute(NumberFormat *nf, int32_t attr, int32_t value) {
    unum_setAttribute(UNUM(nf), (UNumberFormatAttribute)attr, value);
}

void zphp_numfmt_set_double_attribute(NumberFormat *nf, int32_t attr, double value) {
    unum_setDoubleAttribute(UNUM(nf), (UNumberFormatAttribute)attr, value);
}

int32_t zphp_numfmt_get_text_attribute(const NumberFormat *nf, int32_t attr, UChar *buf, int32_t cap, UErrorCode *status) {
    return unum_getTextAttribute(CUNUM(nf), (UNumberFormatTextAttribute)attr, buf, cap, status);
}

void zphp_numfmt_set_text_attribute(NumberFormat *nf, int32_t attr, const UChar *value, int32_t len, UErrorCode *status) {
    unum_setTextAttribute(UNUM(nf), (UNumberFormatTextAttribute)attr, value, len, status);
}

int32_t zphp_numfmt_symbol_count(void) { return UNUM_FORMAT_SYMBOL_COUNT; }

int32_t zphp_numfmt_get_symbol(const NumberFormat *nf, int32_t symbol, UChar *buf, int32_t cap, UErrorCode *status) {
    return unum_getSymbol(CUNUM(nf), (UNumberFormatSymbol)symbol, buf, cap, status);
}

void zphp_numfmt_set_symbol(NumberFormat *nf, int32_t symbol, const UChar *value, int32_t len, UErrorCode *status) {
    unum_setSymbol(UNUM(nf), (UNumberFormatSymbol)symbol, value, len, status);
}

int32_t zphp_numfmt_to_pattern(const NumberFormat *nf, UChar *buf, int32_t cap, UErrorCode *status) {
    return unum_toPattern(CUNUM(nf), 0, buf, cap, status);
}

void zphp_numfmt_apply_pattern(NumberFormat *nf, const UChar *pattern, int32_t len, int32_t *line, int32_t *offset, UErrorCode *status) {
    UParseError pe = {};
    unum_applyPattern(UNUM(nf), 0, pattern, len, &pe, status);
    *line = pe.line;
    *offset = pe.offset;
}

const char *zphp_numfmt_get_locale_by_type(const NumberFormat *nf, int32_t type, UErrorCode *status) {
    return unum_getLocaleByType(CUNUM(nf), (ULocDataLocaleType)type, status);
}

zphp_ustr *zphp_numfmt_format_int32(const NumberFormat *nf, int32_t v, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    icu::FieldPosition pos;
    nf->format(v, *s, pos, *status);
    return s;
}

zphp_ustr *zphp_numfmt_format_int64(const NumberFormat *nf, int64_t v, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    icu::FieldPosition pos;
    nf->format(v, *s, pos, *status);
    return s;
}

zphp_ustr *zphp_numfmt_format_double(const NumberFormat *nf, double v, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    icu::FieldPosition pos;
    nf->format(v, *s, pos, *status);
    return s;
}

// numfmt_format_currency: null when the CurrencyAmount can't be made or
// formatting failed (status says which)
zphp_ustr *zphp_numfmt_format_currency(const NumberFormat *nf, double number, const UChar *currency, int32_t len, UErrorCode *status) {
    UnicodeString ucurrency(currency, len);
    CurrencyAmount *amt = new CurrencyAmount(number, ucurrency.getTerminatedBuffer(), *status);
    if (U_FAILURE(*status)) {
        delete amt;
        return nullptr;
    }
    Formattable fmt;
    fmt.adoptObject(amt);
    UnicodeString *s = new UnicodeString();
    icu::FieldPosition pos;
    nf->format(fmt, *s, pos, *status);
    if (U_FAILURE(*status)) {
        delete s;
        return nullptr;
    }
    return s;
}

// numfmt_parse's NumberFormat::parse, with php's LC_NUMERIC "C" around it
// (ICU_LOCALE_BUG): the result, its error index and new index
Formattable *zphp_numfmt_parse(const NumberFormat *nf, const UChar *text, int32_t len, int32_t position, int32_t *index, int32_t *error_index) {
    UnicodeString ustr(text, len);
    char *oldlocale = nullptr;
    if (const char *cur = setlocale(LC_NUMERIC, nullptr)) oldlocale = strdup(cur);
    setlocale(LC_NUMERIC, "C");
    Formattable *result = new Formattable();
    ParsePosition pp(position);
    nf->parse(ustr, *result, pp);
    *index = pp.getIndex();
    *error_index = pp.getErrorIndex();
    if (oldlocale) {
        setlocale(LC_NUMERIC, oldlocale);
        free(oldlocale);
    }
    return result;
}

void zphp_fmtable_delete(Formattable *f) { delete f; }
int32_t zphp_fmtable_get_long(const Formattable *f, UErrorCode *status) { return f->getLong(*status); }
int64_t zphp_fmtable_get_int64(const Formattable *f, UErrorCode *status) { return f->getInt64(*status); }
double zphp_fmtable_get_double(const Formattable *f, UErrorCode *status) { return f->getDouble(*status); }

// numfmt_parse_currency: false when nothing parsed (U_PARSE_ERROR for
// php); otherwise the index, the number and the ISO currency
int32_t zphp_numfmt_parse_currency(const NumberFormat *nf, const UChar *text, int32_t len, int32_t position, int32_t *index, double *number, zphp_ustr **currency, UErrorCode *status) {
    UnicodeString ustr(text, len);
    ParsePosition pp(position);
    std::unique_ptr<CurrencyAmount> amt(nf->parseCurrency(ustr, pp));
    if (amt == nullptr || pp.getErrorIndex() >= 0) return 0;
    *index = pp.getIndex();
    *number = amt->getNumber().getDouble(*status);
    *currency = new UnicodeString(amt->getISOCurrency(), -1);
    return 1;
}

// ---------------------------------------------------------------- message formats

UMessageFormat *zphp_mf_open(const UChar *pattern, int32_t len, const char *locale, UParseError *pe, UErrorCode *status) {
    return umsg_open(pattern, len, locale, pe, status);
}

void zphp_mf_close(UMessageFormat *f) { umsg_close(f); }
UMessageFormat *zphp_mf_clone(const UMessageFormat *f, UErrorCode *status) { return (UMessageFormat *)umsg_clone(f, status); }

void zphp_mf_apply_pattern(UMessageFormat *f, const UChar *pattern, int32_t len, UParseError *pe, UErrorCode *status) {
    umsg_applyPattern(f, pattern, len, pe, status);
}

const char *zphp_mf_get_locale(const UMessageFormat *f) { return umsg_getLocale(f); }

int32_t zphp_mf_uses_named_arguments(const UMessageFormat *f) {
    return ((const MessageFormat *)f)->usesNamedArguments();
}

// the argument types of a numbered pattern, copied into out (up to cap);
// the count
int32_t zphp_mf_arg_type_list(const UMessageFormat *f, int32_t *out, int32_t cap) {
    int32_t count = 0;
    const Formattable::Type *types = MessageFormatAdapter::zphpGetArgTypeList(*(const MessageFormat *)f, count);
    for (int32_t i = 0; i < count && i < cap; i++) out[i] = (int32_t)types[i];
    return count;
}

int32_t zphp_mf_part_count(const UMessageFormat *f) {
    return MessageFormatAdapter::zphpGetMessagePattern(*(const MessageFormat *)f).countParts();
}

// a part's type, arg type (for ARG_START) and value
void zphp_mf_part(const UMessageFormat *f, int32_t i, int32_t *type, int32_t *arg_type, int32_t *value) {
    const MessagePattern &mp = MessageFormatAdapter::zphpGetMessagePattern(*(const MessageFormat *)f);
    const MessagePattern::Part &p = mp.getPart(i);
    *type = (int32_t)p.getType();
    *arg_type = (int32_t)p.getArgType();
    *value = p.getValue();
}

zphp_ustr *zphp_mf_part_substring(const UMessageFormat *f, int32_t i) {
    const MessagePattern &mp = MessageFormatAdapter::zphpGetMessagePattern(*(const MessageFormat *)f);
    return new UnicodeString(mp.getSubstring(mp.getPart(i)));
}

// php's dynamic_cast to DateFormat: ICU's own class ids, since RTTI
// doesn't cross from the libstdc++-built library to this libc++ object. the
// date formats MessageFormat makes are SimpleDateFormats
static DateFormat *asDateFormat(const icu::Format *f) {
    if (f != nullptr && f->getDynamicClassID() == icu::SimpleDateFormat::getStaticClassID()) {
        return static_cast<DateFormat *>(const_cast<icu::Format *>(f));
    }
    return nullptr;
}

// umsg_set_timezone's walk: -1 when getFormats has no array, else how many
// subformats are date formats
int32_t zphp_mf_date_format_count(const UMessageFormat *f) {
    int32_t count = 0;
    const icu::Format **formats = ((MessageFormat *)f)->getFormats(count);
    if (formats == nullptr) return -1;
    int32_t n = 0;
    for (int32_t i = 0; i < count; i++) {
        if (asDateFormat(formats[i]) != nullptr) n++;
    }
    return n;
}

void zphp_mf_adopt_time_zone(UMessageFormat *f, const TimeZone *tz) {
    int32_t count = 0;
    const icu::Format **formats = ((MessageFormat *)f)->getFormats(count);
    if (formats == nullptr) return;
    for (int32_t i = 0; i < count; i++) {
        DateFormat *df = asDateFormat(formats[i]);
        if (df != nullptr) df->adoptTimeZone(tz->clone());
    }
}

// the arguments umsg_format_helper collects: a name and a Formattable each
struct zphp_mf_args {
    std::vector<Formattable> values;
    std::vector<UnicodeString> names;
};

zphp_mf_args *zphp_mf_args_new(int32_t count) {
    zphp_mf_args *a = new zphp_mf_args();
    a->values.resize(count);
    a->names.resize(count);
    return a;
}

void zphp_mf_args_free(zphp_mf_args *a) { delete a; }

void zphp_mf_args_set_name(zphp_mf_args *a, int32_t i, const UChar *name, int32_t len) {
    a->names[i] = UnicodeString(name, len);
}

void zphp_mf_args_set_string(zphp_mf_args *a, int32_t i, const UChar *s, int32_t len) {
    a->values[i].adoptString(new UnicodeString(s, len));
}

void zphp_mf_args_set_double(zphp_mf_args *a, int32_t i, double d) { a->values[i].setDouble(d); }
void zphp_mf_args_set_long(zphp_mf_args *a, int32_t i, int32_t l) { a->values[i].setLong(l); }
void zphp_mf_args_set_int64(zphp_mf_args *a, int32_t i, int64_t l) { a->values[i].setInt64(l); }
void zphp_mf_args_set_date(zphp_mf_args *a, int32_t i, double d) { a->values[i].setDate(d); }

zphp_ustr *zphp_mf_format(const UMessageFormat *f, zphp_mf_args *a, int32_t count, UErrorCode *status) {
    UnicodeString *s = new UnicodeString();
    ((const MessageFormat *)f)->format(a->names.empty() ? nullptr : &a->names[0], a->values.empty() ? nullptr : &a->values[0], count, *s, *status);
    return s;
}

// umsg_parse_helper's MessageFormat::parse: the results (delete with
// zphp_mf_results_free) and their count
Formattable *zphp_mf_parse(const UMessageFormat *f, const UChar *src, int32_t len, int32_t *count, UErrorCode *status) {
    UnicodeString s(src, len);
    return ((const MessageFormat *)f)->parse(s, *count, *status);
}

void zphp_mf_results_free(Formattable *r) { delete[] r; }
int32_t zphp_mf_result_type(const Formattable *r, int32_t i) { return (int32_t)r[i].getType(); }
double zphp_mf_result_date(const Formattable *r, int32_t i) { return r[i].getDate(); }
double zphp_mf_result_double(const Formattable *r, int32_t i) { return r[i].getDouble(); }
int32_t zphp_mf_result_long(const Formattable *r, int32_t i) { return r[i].getLong(); }
int64_t zphp_mf_result_int64(const Formattable *r, int32_t i) { return r[i].getInt64(); }

zphp_ustr *zphp_mf_result_string(const Formattable *r, int32_t i) {
    UnicodeString *s = new UnicodeString();
    r[i].getString(*s);
    return s;
}

// ---------------------------------------------------------------- list formats

ListFormatter *zphp_listfmt_create(const char *locale, int32_t type, int32_t width, UErrorCode *status) {
    return ListFormatter::createInstance(Locale(locale), (UListFormatterType)type, (UListFormatterWidth)width, *status);
}

void zphp_listfmt_delete(ListFormatter *lf) { delete lf; }

// items are UTF-16 strings: pointers and lengths
zphp_ustr *zphp_listfmt_format(const ListFormatter *lf, const UChar *const *items, const int32_t *lens, int32_t count, UErrorCode *status) {
    std::unique_ptr<UnicodeString[]> strs(new UnicodeString[count]);
    for (int32_t i = 0; i < count; i++) strs[i] = UnicodeString(items[i], lens[i]);
    UnicodeString *s = new UnicodeString();
    lf->format(strs.get(), count, *s, *status);
    return s;
}

// ---------------------------------------------------------------- number range formats

// through ICU's C api: the C++ builder chain destroys temporaries whose
// template destructors msys2's ICU dll doesn't export
typedef UNumberRangeFormatter zphp_rangefmt;

// createFromSkeleton: null with status set when the skeleton is refused
zphp_rangefmt *zphp_rangefmt_create(const char *skeleton, int32_t skeleton_len, const char *locale, int32_t collapse, int32_t fallback, UErrorCode *status) {
    UnicodeString skeleton_ustr(skeleton, skeleton_len);
    UParseError perror;
    zphp_rangefmt *f = unumrf_openForSkeletonWithCollapseAndIdentityFallback(
        skeleton_ustr.getBuffer(), skeleton_ustr.length(), (UNumberRangeCollapse)collapse,
        (UNumberRangeIdentityFallback)fallback, locale, &perror, status);
    if (U_FAILURE(*status)) {
        if (f) unumrf_close(f);
        return nullptr;
    }
    return f;
}

void zphp_rangefmt_delete(zphp_rangefmt *f) { unumrf_close(f); }

static Formattable rangeFormattable(int32_t is_double, double d, int64_t l) {
    Formattable f;
    if (is_double) f.setDouble(d);
    else f.setInt64(l);
    return f;
}

zphp_ustr *zphp_rangefmt_format(const zphp_rangefmt *f, int32_t start_double, double start_d, int64_t start_l, int32_t end_double, double end_d, int64_t end_l, UErrorCode *status) {
    Formattable first = rangeFormattable(start_double, start_d, start_l);
    Formattable second = rangeFormattable(end_double, end_d, end_l);
    // the digits formatFormattableRange formats (a double's shortest
    // round-trip form). the C api takes inputs as identical only when both
    // are the same pointer, where the C++ one compares the Formattables
    icu::StringPiece a = first.getDecimalNumber(*status);
    icu::StringPiece b = first == second ? a : second.getDecimalNumber(*status);
    UFormattedNumberRange *result = unumrf_openResult(status);
    UnicodeString *out = new UnicodeString();
    if (U_SUCCESS(*status)) {
        unumrf_formatDecimalRange(f, a.data(), a.size(), b.data(), b.size(), result, status);
        int32_t len = 0;
        const UChar *text = ufmtval_getString(unumrf_resultAsValue(result, status), &len, status);
        if (U_SUCCESS(*status)) out->setTo(text, len);
    }
    if (result) unumrf_closeResult(result);
    return out;
}

} // extern "C"
