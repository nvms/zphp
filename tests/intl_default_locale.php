<?php
// the default locale is intl.default_locale, which locale_set_default sets
ini_set('intl.default_locale', 'pt_PT');
var_dump(locale_get_default(), Locale::getDefault());
var_dump(locale_set_default('de_DE'), ini_get('intl.default_locale'), locale_get_default());
var_dump(Locale::setDefault('fr_FR'), ini_get('intl.default_locale'));
$f = new IntlDateFormatter(null, IntlDateFormatter::SHORT, IntlDateFormatter::SHORT, 'UTC');
var_dump($f->getLocale(ULOC_VALID_LOCALE));
var_dump(IntlCalendar::createInstance('UTC')->getLocale(ULOC_VALID_LOCALE));
ini_restore('intl.default_locale');
var_dump(ini_get('intl.default_locale'));
try {
    locale_set_default("de\0DE");
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
// an empty locale is the default one
Locale::setDefault('de_DE');
var_dump((new NumberFormatter('', NumberFormatter::DECIMAL))->format(1234.5));
var_dump(locale_get_display_language('fr'), locale_is_right_to_left(''));
Locale::setDefault('he');
var_dump(locale_is_right_to_left(''));
