// the BreakIterator calls php's breakiterator/ makes that ICU's C api has
// no function for. a UBreakIterator is ICU's BreakIterator, so the zig port
// keeps ubrk_* handles and these reach the C++ object behind them. no RTTI
// crosses into ICU (the shim's libc++ isn't ICU's libstdc++): class checks
// compare getDynamicClassID()

#include <unicode/brkiter.h>
#include <unicode/locid.h>
#include <unicode/rbbi.h>
#include <unicode/ubrk.h>
#include <unicode/unistr.h>
#include <string.h>

using icu::BreakIterator;
using icu::RuleBasedBreakIterator;
using icu::UnicodeString;

static const BreakIterator *biter(const UBreakIterator *bi) {
    return reinterpret_cast<const BreakIterator *>(bi);
}

extern "C" {

// breakiterator_object_create's class choice
int32_t zphp_brkx_is_rbbi(const UBreakIterator *bi) {
    return biter(bi)->getDynamicClassID() == RuleBasedBreakIterator::getStaticClassID();
}

// BreakIterator::next(int32_t)
int32_t zphp_brkx_next_n(UBreakIterator *bi, int32_t n) {
    return reinterpret_cast<BreakIterator *>(bi)->next(n);
}

// BreakIterator_compare_objects' `*bio1->biter == *bio2->biter`
int32_t zphp_brkx_equals(const UBreakIterator *a, const UBreakIterator *b) {
    return *biter(a) == *biter(b);
}

// RuleBasedBreakIterator::getRules, as a heap UnicodeString (zphp_ustr_*)
UnicodeString *zphp_brkx_get_rules(const UBreakIterator *bi) {
    return new UnicodeString(static_cast<const RuleBasedBreakIterator *>(biter(bi))->getRules());
}

// BreakIterator::getLocale(type).getName(), copied into buf (a Locale
// names "root" as ""); the length, or -1 when it doesn't fit
int32_t zphp_brkx_get_locale(const UBreakIterator *bi, int32_t type, char *buf, int32_t cap, UErrorCode *status) {
    icu::Locale locale = biter(bi)->getLocale((ULocDataLocaleType)type, *status);
    const char *name = locale.getName();
    size_t n = strlen(name);
    if ((int32_t)n >= cap) return -1;
    memcpy(buf, name, n + 1);
    return (int32_t)n;
}

// the namespace ICU's classes live in (icu_78), for the mangled class name
// BreakIterator's debug info shows
#define ZPHP_STR(x) #x
#define ZPHP_XSTR(x) ZPHP_STR(x)
const char *zphp_brkx_icu_namespace(void) { return ZPHP_XSTR(U_ICU_NAMESPACE); }

} // extern "C"
