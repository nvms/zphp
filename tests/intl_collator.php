<?php
// Collator and the collator_* functions: sorting rules, attributes, errors

$c = new Collator('en_US');
var_dump($c->compare('a', 'B'), collator_compare($c, 'b', 'a'), $c->compare('x', 'x'));

// the regular order: two numeric strings compare as numbers, anything else
// against a string compares as php does
$a = ['10', '9', 'b', 'a', 'B', 2, 1.5, '1e1'];
var_dump($c->sort($a), $a);
$a = ['x' => '10', 'y' => '9', 'z' => 'b'];
var_dump($c->asort($a), $a);
$a = ['10', '9', 'b', 'a'];
var_dump($c->sort($a, Collator::SORT_STRING), $a);
$a = ['10', ' 9', '1.5e1', 'x', 3];
var_dump(collator_sort($c, $a, Collator::SORT_NUMERIC), $a);
$a = ['b', 'a', 'C', 'c'];
var_dump($c->sortWithSortKeys($a), $a);

// strings sort through __toString
class Name {
    public function __construct(private string $n) {}
    public function __toString(): string { return $this->n; }
}
$a = [new Name('b'), 'a', new Name('c')];
$c->sort($a, Collator::SORT_STRING);
var_dump(array_map('strval', $a));

// a string that isn't UTF-8 stops the sort and leaves the array alone
$a = ['b', "\xff", 'a'];
var_dump($c->sort($a), $a);
var_dump($c->getErrorCode(), $c->getErrorMessage(), intl_get_error_message());

class Bad {
    public function __toString(): string { return "\xff"; }
}
$a = ['b', new Bad(), 'a'];
var_dump($c->sort($a, Collator::SORT_STRING), $c->getErrorMessage());

class Boom {
    public function __toString(): string { throw new Exception('boom'); }
}
$a = ['b', new Boom(), 'a'];
try {
    $c->sort($a, Collator::SORT_STRING);
} catch (Exception $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
var_dump(count($a), $a[0]);

// attributes and strength
var_dump($c->getStrength(), $c->setStrength(Collator::PRIMARY), $c->getStrength());
var_dump($c->compare('a', 'A'));
var_dump($c->setAttribute(Collator::NUMERIC_COLLATION, Collator::ON), $c->getAttribute(Collator::NUMERIC_COLLATION));
var_dump($c->compare('a10', 'a9'));
var_dump($c->getAttribute(1000), $c->getErrorCode(), $c->getErrorMessage());
var_dump(collator_get_locale($c, Locale::VALID_LOCALE));
var_dump(bin2hex($c->getSortKey('')));

// construction
var_dump(collator_create(str_repeat('a', 200)), intl_get_error_message());
try {
    new Collator(str_repeat('a', 200));
} catch (IntlException $e) {
    echo $e->getMessage(), "\n";
}
try {
    $c->__construct('en');
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
class MyCollator extends Collator {
    public function __construct() {}
}
$m = new MyCollator();
try {
    $m->compare('a', 'b');
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
var_dump($m->getErrorMessage());
try {
    clone $c;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    collator_compare(new stdClass, 'a', 'b');
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
