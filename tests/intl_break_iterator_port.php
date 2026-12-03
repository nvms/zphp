<?php
// IntlBreakIterator and its subclasses, IntlPartsIterator, ported from
// php's breakiterator/

$bi = IntlBreakIterator::createWordInstance('en');
var_dump(get_class($bi), $bi->getText());
var_dump($bi->setText('foo bar, baz'), $bi->getText());
var_dump($bi->first(), $bi->next(), $bi->next(2), $bi->current(), $bi->previous(), $bi->last(), $bi->next());
var_dump($bi->following(5), $bi->preceding(5), $bi->isBoundary(3), $bi->isBoundary(4), $bi->current());
var_dump($bi->getLocale(Locale::VALID_LOCALE), $bi->getErrorCode(), $bi->getErrorMessage());
var_dump(iterator_to_array($bi));
foreach ($bi as $k => $v) echo "$k:$v ";
echo "\n";
var_dump($bi->getRuleStatus() >= 0, is_array($bi->getRuleStatusVec()));

foreach ([IntlPartsIterator::KEY_SEQUENTIAL, IntlPartsIterator::KEY_LEFT, IntlPartsIterator::KEY_RIGHT] as $type) {
    var_dump(iterator_to_array($bi->getPartsIterator($type)));
    foreach ($bi->getPartsIterator($type) as $k => $v) echo "$k=[$v] ";
    echo "\n";
}
$pi = $bi->getPartsIterator();
var_dump(get_class($pi), $pi->getBreakIterator() === $bi, $pi->getRuleStatus() >= 0);
$pi->rewind();
var_dump($pi->valid(), $pi->current(), $pi->key());
$pi->next();
var_dump($pi->current(), $pi->key());

// php's code point iterator
$cp = IntlBreakIterator::createCodePointInstance();
var_dump(get_class($cp), $cp->getLastCodePoint());
$cp->setText("aé€😀");
var_dump($cp->first(), $cp->getLastCodePoint(), $cp->next(), $cp->getLastCodePoint(), $cp->next(), $cp->next(), dechex($cp->getLastCodePoint()));
var_dump($cp->next(), $cp->getLastCodePoint(), $cp->next(), $cp->getLastCodePoint());
var_dump($cp->last(), $cp->previous(), dechex($cp->getLastCodePoint()), $cp->previous());
var_dump($cp->following(2), $cp->preceding(5), $cp->isBoundary(2), $cp->isBoundary(3), $cp->next(-2), $cp->next(9));
var_dump(iterator_to_array($cp), iterator_to_array($cp->getPartsIterator(IntlPartsIterator::KEY_RIGHT)));
var_dump($cp->getLocale(Locale::ACTUAL_LOCALE));

// clones and equality
$c1 = IntlBreakIterator::createCharacterInstance('en');
$c1->setText('abc');
$c2 = clone $c1;
var_dump($c1 == $c2, $c2->getText(), $c2->next());
var_dump($c1 == $c2);
$c2->first();
var_dump($c1 == $c2);
$cc = clone $cp;
var_dump($cc == $cp, $cc->getLastCodePoint() === $cp->getLastCodePoint());

// rules
$rules = '$LN = [[:letter:] [:number:]]; $S = [.;,:]; !!forward; $LN+ {1}; $S+ {42}; !!reverse; $LN+ {1}; $S+ {42}; !!safe_forward; !!safe_reverse;';
$rb = new IntlRuleBasedBreakIterator($rules);
$rb->setText('sdfkjsdf88á.... ,;');
foreach ($rb as $p) echo $p, ':', $rb->getRuleStatus(), ' ';
echo "\n";
$compiled = new IntlRuleBasedBreakIterator($rb->getBinaryRules(), true);
$compiled->setText('ab,cd');
var_dump(iterator_to_array($compiled), $compiled->getRuleStatusVec());
var_dump(strlen($rb->getRules()) > 0);

foreach ([
    fn() => new IntlBreakIterator(),
    fn() => new IntlRuleBasedBreakIterator('[[[['),
    fn() => new IntlRuleBasedBreakIterator('garbage', true),
    fn() => $rb->__construct($rules),
    fn() => $bi->getLocale(5),
    fn() => $bi->getPartsIterator(9),
    fn() => $bi->following(PHP_INT_MAX),
    fn() => $bi->isBoundary(-PHP_INT_MAX),
    fn() => $bi->next(1 << 40),
] as $f) {
    try {
        $f();
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
var_dump(intl_get_error_code());

class Unbuilt extends IntlRuleBasedBreakIterator { public function __construct() {} }
$u = new Unbuilt();
var_dump($u);
foreach ([fn() => $u->first(), fn() => clone $u, function () use ($u) { foreach ($u as $x) {} }] as $f) {
    try {
        $f();
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
var_dump($bi == $cp, $u == new Unbuilt());
