// the BreakIterator calls php's breakiterator/ makes that ICU's C api has
// no function for. a UBreakIterator is ICU's BreakIterator, so the zig port
// keeps ubrk_* handles and these reach the C++ object behind them. no RTTI
// crosses into ICU (the shim's libc++ isn't ICU's libstdc++): class checks
// compare getDynamicClassID()

#include <unicode/brkiter.h>
#include <unicode/rbbi.h>
#include <unicode/ubrk.h>
#include <unicode/unistr.h>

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

} // extern "C"
