<?php
// idn_to_ascii and idn_to_utf8, ported from php's idn/idn.cpp

var_dump(idn_to_ascii("bücher.de"));
var_dump(idn_to_utf8("xn--bcher-kva.de"));
var_dump(idn_to_ascii("Fass.DE", IDNA_DEFAULT, INTL_IDNA_VARIANT_UTS46, $info));
var_dump($info);
var_dump(idn_to_ascii("faß.de", IDNA_NONTRANSITIONAL_TO_ASCII, INTL_IDNA_VARIANT_UTS46, $info));
var_dump($info);

// a label error makes the result false, the info still says why
var_dump(idn_to_ascii("a-.b", IDNA_CHECK_BIDI, INTL_IDNA_VARIANT_UTS46, $info));
var_dump($info['errors'] === IDNA_ERROR_TRAILING_HYPHEN, $info['result']);
var_dump(idn_to_utf8("xn--a.b", 0, INTL_IDNA_VARIANT_UTS46, $info));
var_dump($info['errors'] & IDNA_ERROR_PUNYCODE ? 'punycode' : 'other');

// too long for the buffer
var_dump(idn_to_ascii(str_repeat('a', 300)));
var_dump(intl_get_error_code());

$info = 'previous';
try {
    idn_to_ascii('', 0, INTL_IDNA_VARIANT_UTS46, $info);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
var_dump($info);
try {
    idn_to_utf8('x', 0, 0);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    idn_to_ascii('x', 0, 2);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
