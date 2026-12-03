<?php
// Locale and the locale_* functions

var_dump(Locale::getPrimaryLanguage('de_Latn_DE'), locale_get_script('de_Latn_DE'), Locale::getRegion('de_Latn_DE'));
var_dump(Locale::getRegion('de'), Locale::getRegion('i-klingon'), intl_get_error_message());
var_dump(Locale::getPrimaryLanguage(str_repeat('x', 200)), intl_get_error_message());
var_dump(Locale::canonicalize('EN-us'), locale_canonicalize('de__POSIX'));

var_dump(Locale::getDisplayLanguage('fr', 'en'), Locale::getDisplayRegion('de-DE', 'en'), Locale::getDisplayName('en_US', 'en'));
var_dump(Locale::getDisplayLanguage('i-klingon', 'en'), Locale::getDisplayRegion('i-klingon', 'en'));
var_dump(Locale::getDisplayName(str_repeat('a', 200)), intl_get_error_message());
var_dump(Locale::getKeywords('de_DE@currency=EUR;collation=PHONEBOOK'), Locale::getKeywords('de_DE'));

var_dump(Locale::parseLocale('sl_Latn_IT_nedis_rozaj-x-prv1-prv2'));
var_dump(Locale::parseLocale('i-enochian'), Locale::parseLocale('x-private'));
var_dump(Locale::getAllVariants('sl_IT_nedis_KIRTI'), Locale::getAllVariants('sl_IT_nedis-a-kirti-x-xyz'));

var_dump(Locale::composeLocale(['language' => 'de', 'script' => 'Latn', 'region' => 'DE', 'variant' => ['a', 'b'], 'private' => 'prv1']));
var_dump(Locale::composeLocale(['language' => 'en', 'variant0' => 'x1', 'variant2' => 'x3', 'private1' => 'p']));
var_dump(Locale::composeLocale(['grandfathered' => 'i-klingon', 'language' => 'de']));
var_dump(Locale::composeLocale(['language' => 'de', 'region' => 5]), intl_get_error_message());
var_dump(Locale::composeLocale([]));
try {
    Locale::composeLocale(['region' => 'DE']);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

foreach (['de-DE', 'de_DE', 'de', 'en'] as $range) {
    var_dump(Locale::filterMatches('de-DE-1996', $range), locale_filter_matches('de-DE@currency=EUR', $range, true));
}
var_dump(Locale::filterMatches('de', '*'));

$tags = ['de-DEVA', 'de-DE-1996', 'de', 'de-De', 'zh_Hans', 'sl_IT'];
var_dump(Locale::lookup($tags, 'de-DE-1996-x-prv1'), Locale::lookup($tags, 'de-DE-1996-x-prv1', true));
var_dump(Locale::lookup($tags, 'fr', false, 'en'), Locale::lookup([], 'de'), Locale::lookup(['de', ''], 'fr'), intl_get_error_message());
try {
    Locale::lookup(['de', 1], 'de');
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
try {
    locale_lookup(['de'], "de\0");
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

var_dump(Locale::acceptFromHttp('fr-CH, fr;q=0.9, en;q=0.8'), Locale::acceptFromHttp(str_repeat('a', 200)), intl_get_error_message());
var_dump(Locale::isRightToLeft('ar'), Locale::isRightToLeft('en'));
var_dump(Locale::addLikelySubtags('zh'), Locale::minimizeSubtags('zh_Hans_CN'));

var_dump(Locale::setDefault('fr_FR'), Locale::getDefault(), ini_get('intl.default_locale'));
var_dump(Locale::getPrimaryLanguage(''));
