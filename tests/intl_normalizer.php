<?php
// Normalizer and the normalizer_* functions, ported from php's
// normalizer/normalizer_normalize.cpp

foreach (['FORM_D', 'NFD', 'FORM_KD', 'NFKD', 'FORM_C', 'NFC', 'FORM_KC', 'NFKC', 'FORM_KC_CF', 'NFKC_CF'] as $c) {
    echo $c, ' = ', constant("Normalizer::$c"), "\n";
}

$s = "e\u{301}\u{fb01}";
foreach ([Normalizer::FORM_C, Normalizer::FORM_D, Normalizer::FORM_KC, Normalizer::FORM_KD, Normalizer::FORM_KC_CF] as $form) {
    $n = normalizer_normalize($s, $form);
    echo $form, ': ', bin2hex($n), ' ', var_export(Normalizer::isNormalized($n, $form), true), "\n";
}

try {
    Normalizer::normalize('x', 1);
} catch (ValueError $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
try {
    normalizer_is_normalized('x', 99);
} catch (ValueError $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}

var_dump(normalizer_normalize("\xff"));
var_dump(intl_get_error_code(), intl_get_error_message());
var_dump(Normalizer::isNormalized("\xc3"));
var_dump(intl_get_error_message());

// the raw Decomposition_Mapping of one code point
foreach (["\u{e9}", "\u{1e9b}", "a", "\u{fb01}", "\u{2126}"] as $c) {
    var_dump(bin2hex(Normalizer::getRawDecomposition($c) ?? 'null'));
}
var_dump(normalizer_get_raw_decomposition("\u{fb01}", Normalizer::FORM_KC));
var_dump(normalizer_get_raw_decomposition("ab"));
var_dump(intl_get_error_code(), intl_get_error_message());
var_dump(normalizer_get_raw_decomposition(""));
var_dump(intl_get_error_message());
var_dump(normalizer_get_raw_decomposition("\xe9"));
var_dump(intl_get_error_message());
var_dump(normalizer_normalize(''));
var_dump(intl_get_error_code());
