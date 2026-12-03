<?php
// NumberFormatter and the numfmt_* functions

$f = new NumberFormatter('en_US', NumberFormatter::DECIMAL);
var_dump($f->format(1234.5), $f->format(-42), numfmt_format($f, '7.25'), $f->format(3.9, NumberFormatter::TYPE_INT32));
var_dump($f->format(2 ** 40, NumberFormatter::TYPE_INT32), $f->format(1e30, NumberFormatter::TYPE_DOUBLE));
var_dump($f->parse('1,234.5'), $f->parse('1,234.5', NumberFormatter::TYPE_INT64), $f->parse('x'), $f->getErrorCode(), $f->getErrorMessage());

$pos = 2;
var_dump($f->parse('xx12.5yy', NumberFormatter::TYPE_DOUBLE, $pos), $pos);
$pos = 0;
var_dump(numfmt_parse($f, 'zz', NumberFormatter::TYPE_DOUBLE, $pos), $pos, intl_get_error_message());
$pos = null;
var_dump($f->parse('3', NumberFormatter::TYPE_INT32, $pos), $pos);

$p = new NumberFormatter('en_US', NumberFormatter::PERCENT);
var_dump($p->format(0.125));
$s = new NumberFormatter('en', NumberFormatter::SPELLOUT);
var_dump($s->format(123));
$c = numfmt_create('en_US', NumberFormatter::CURRENCY);
var_dump($c->formatCurrency(1234.5, 'USD'));
$cur = 'none';
var_dump($c->parseCurrency('$12.50', $cur), $cur);
var_dump($c->parseCurrency('nothing', $cur), $cur, $c->getErrorMessage());

// attributes, symbols, pattern
var_dump($f->getAttribute(NumberFormatter::MAX_FRACTION_DIGITS), $f->setAttribute(NumberFormatter::MAX_FRACTION_DIGITS, 1), $f->format(1.25));
var_dump($f->setAttribute(NumberFormatter::ROUNDING_INCREMENT, 0.5), $f->getAttribute(NumberFormatter::ROUNDING_INCREMENT), $f->format(1.3));
var_dump($f->getAttribute(100), $f->getErrorCode(), $f->getErrorMessage(), intl_get_error_code());
var_dump($f->getSymbol(NumberFormatter::DECIMAL_SEPARATOR_SYMBOL), $f->setSymbol(NumberFormatter::DECIMAL_SEPARATOR_SYMBOL, ','), $f->getSymbol(NumberFormatter::DECIMAL_SEPARATOR_SYMBOL));
var_dump($f->getSymbol(100), intl_get_error_message());
var_dump($f->getTextAttribute(NumberFormatter::NEGATIVE_PREFIX), $f->setTextAttribute(NumberFormatter::NEGATIVE_PREFIX, '~'), $f->format(-5));
$g = new NumberFormatter('en_US', NumberFormatter::PATTERN_DECIMAL, '#,##0.00');
var_dump($g->getPattern(), $g->format(1234.5), $g->setPattern('0.0#'), $g->format(3.14159));
var_dump($g->setPattern("#,##0.0#;(#)'"), $g->getErrorMessage());
var_dump($f->getLocale(), numfmt_get_locale($f, Locale::VALID_LOCALE));

// errors and construction
// 4 is the deprecated NumberFormatter::TYPE_CURRENCY
foreach ([4, 99] as $t) {
    foreach ([fn() => $f->format(1, $t), fn() => numfmt_format($f, 1, $t), fn() => $f->parse('1', $t), fn() => numfmt_parse($f, '1', $t)] as $fn) {
        try {
            $fn();
        } catch (ValueError $e) {
            echo $e->getMessage(), "\n";
        }
    }
}
$big = 2 ** 33;
try {
    $f->parse('1', NumberFormatter::TYPE_DOUBLE, $big);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
var_dump(numfmt_create('en_US', 1000), intl_get_error_message());
try {
    new NumberFormatter('en_US', 1000);
} catch (IntlException $e) {
    echo $e->getMessage(), "\n";
}
try {
    new NumberFormatter('xx', NumberFormatter::DECIMAL);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    $f->__construct('en', 1);
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
class MyFormatter extends NumberFormatter {
    public function __construct() {}
}
$m = new MyFormatter();
try {
    $m->format(1);
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    clone $m;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
$h = clone $g;
var_dump($h->format(2.5));
var_dump(U_MULTIPLE_DECIMAL_SEPERATORS === U_MULTIPLE_DECIMAL_SEPARATORS);
