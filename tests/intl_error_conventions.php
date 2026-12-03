<?php
// intl's error conventions: the global error, per-object errors, IntlException
// under intl.use_exceptions and warnings at intl.error_level
ini_set('intl.default_locale', 'en_US');
date_default_timezone_set('UTC');

var_dump(ini_get('intl.use_exceptions'), ini_get('intl.error_level'), ini_get('intl.default_locale'));
var_dump(INTL_MAX_LOCALE_LEN, ULOC_ACTUAL_LOCALE, ULOC_VALID_LOCALE, U_ZERO_ERROR, U_ILLEGAL_ARGUMENT_ERROR, U_USING_DEFAULT_WARNING);
var_dump(intl_error_name(U_ILLEGAL_ARGUMENT_ERROR), intl_error_name(U_USING_FALLBACK_WARNING), intl_error_name(U_BUFFER_OVERFLOW_ERROR));
var_dump(intl_is_failure(U_ZERO_ERROR), intl_is_failure(U_USING_DEFAULT_WARNING), intl_is_failure(U_ILLEGAL_ARGUMENT_ERROR));
var_dump(get_parent_class('IntlException'));

$cal = IntlCalendar::createInstance('UTC');
var_dump($cal->isWeekend(), intl_get_error_code(), intl_get_error_message());

// a failure on an object sets both its error and the global one
var_dump(intltz_get_display_name(intltz_create_time_zone('UTC'), false, 99));
var_dump(intl_get_error_code(), intl_get_error_message());
$tz = IntlTimeZone::createTimeZone('UTC');
var_dump($tz->getDisplayName(false, 42), $tz->getErrorCode(), $tz->getErrorMessage());
// the next call resets them
var_dump($tz->getID(), $tz->getErrorCode(), $tz->getErrorMessage(), intl_get_error_code());

// the error functions themselves leave the global error alone
intltz_get_windows_id('No/Such_Zone');
var_dump(intl_get_error_code(), intl_get_error_message(), intl_get_error_code());

// static functions only set the global error
var_dump(intltz_get_region('No/Such_Zone'), intl_get_error_message());

// intl.error_level warns, naming the function
ini_set('intl.error_level', E_WARNING);
var_dump($tz->getDisplayName(false, 42));
ini_set('intl.error_level', 0);

// intl.use_exceptions throws IntlException with the function's name
ini_set('intl.use_exceptions', 1);
try {
    $tz->getDisplayName(false, 42);
} catch (IntlException $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
try {
    datefmt_create('en_US', 99, 0);
} catch (IntlException $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
ini_set('intl.use_exceptions', 0);
var_dump(datefmt_create('en_US', 99, 0), intl_get_error_message());

// constructors always throw
try {
    new IntlDateFormatter('en_US', 99, 0);
} catch (IntlException $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
try {
    new IntlGregorianCalendar('No/Such_Zone');
} catch (IntlException $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
var_dump(ini_get('intl.use_exceptions'));

// an empty default locale is refused
var_dump(ini_set('intl.default_locale', ''), ini_get('intl.default_locale'));
