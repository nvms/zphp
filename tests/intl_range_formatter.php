<?php
// IntlNumberRangeFormatter and IntlListFormatter's error conventions

$f = IntlNumberRangeFormatter::createFromSkeleton('precision-integer', 'en_US', IntlNumberRangeFormatter::COLLAPSE_AUTO, IntlNumberRangeFormatter::IDENTITY_FALLBACK_SINGLE_VALUE);
var_dump($f->format(1, 5), $f->format(1.4, 5.6), $f->format(3, 3), $f->getErrorCode(), $f->getErrorMessage());
$g = IntlNumberRangeFormatter::createFromSkeleton('', 'en_US', IntlNumberRangeFormatter::COLLAPSE_NONE, IntlNumberRangeFormatter::IDENTITY_FALLBACK_RANGE);
var_dump($g->format(2.5, 2.5));

foreach ([
    fn() => IntlNumberRangeFormatter::createFromSkeleton('not a skeleton', 'en_US', 0, 0),
    fn() => IntlNumberRangeFormatter::createFromSkeleton('', 'en_US', 9, 0),
    fn() => IntlNumberRangeFormatter::createFromSkeleton('', 'en_US', 0, 9),
    fn() => IntlNumberRangeFormatter::createFromSkeleton('', 'xx', 0, 0),
    fn() => IntlNumberRangeFormatter::createFromSkeleton('', str_repeat('a', 200), 0, 0),
    fn() => new IntlNumberRangeFormatter(),
    fn() => clone $f,
] as $fn) {
    try {
        $fn();
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
var_dump(intl_get_error_code(), intl_get_error_message());
try {
    $f->dynamic = 1;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    serialize($f);
} catch (Exception $e) {
    echo $e->getMessage(), "\n";
}

$l = new IntlListFormatter('en_US');
var_dump($l->format(['a', 'b', 'c']), $l->format([]), $l->format([1, 2.5]));
var_dump($l->format(['a', "\xff"]), $l->getErrorCode(), $l->getErrorMessage(), intl_get_error_message());
try {
    $l->__construct('en');
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
foreach ([['xx'], ['en', 7], ['en', 0, 7], [str_repeat('a', 200)]] as $args) {
    try {
        new IntlListFormatter(...$args);
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
}

// identical inputs format as one value; equal values of different types
// count as identical only after rounding
$nrf = IntlNumberRangeFormatter::createFromSkeleton('measure-unit/length-meter', 'en_US', IntlNumberRangeFormatter::COLLAPSE_AUTO, IntlNumberRangeFormatter::IDENTITY_FALLBACK_APPROXIMATELY_OR_SINGLE_VALUE);
var_dump($nrf->format(5, 5), $nrf->format(5.0001, 5.0001), $nrf->format(5, 5.0), $nrf->format(PHP_INT_MAX, PHP_INT_MAX));
