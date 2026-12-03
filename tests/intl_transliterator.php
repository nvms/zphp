<?php
// Transliterator and the transliterator_* functions, ported from php's
// transliterator/transliterator_methods.cpp

$t = Transliterator::create('Latin-Greek');
var_dump($t->id);
var_dump($t->transliterate('abc'));
$inv = $t->createInverse();
var_dump($inv->id, $inv->transliterate('αβγ'));
var_dump(transliterator_create_inverse($inv)->id);
var_dump($t);
$c = clone $t;
var_dump($c->id, $c->transliterate('xyz'));

// rules, and their parse errors
$r = Transliterator::createFromRules('a > b; c > d;', Transliterator::REVERSE);
var_dump($r->id, $r->transliterate('bd'));
var_dump(Transliterator::createFromRules('a >'));
var_dump(intl_get_error_message());
var_dump(transliterator_create_from_rules("\xff"));
var_dump(intl_get_error_message());

// ids
var_dump(Transliterator::create('no such id'));
var_dump(intl_get_error_code(), intl_get_error_message());
var_dump(transliterator_create("a\0b"));
var_dump(intl_get_error_message());
var_dump(in_array('Latin-Greek', transliterator_list_ids()));

// ranges count UTF-16 code units
var_dump(transliterator_transliterate('Latin-Greek', 'abcdef', 2, 4));
var_dump(transliterator_transliterate($t, 'abc', 0, 4));
var_dump($t->getErrorCode(), $t->getErrorMessage());
var_dump(transliterator_get_error_code($t), transliterator_get_error_message($t));
var_dump($t->transliterate("\xff"));
var_dump($t->getErrorMessage());
var_dump(transliterator_transliterate('no such id', 'x'));
var_dump(intl_get_error_message());

foreach ([[1, 0], [-1, -1], [0, -2]] as [$s, $e]) {
    try {
        transliterator_transliterate($t, 'abc', $s, $e);
    } catch (ValueError $ex) {
        echo $ex->getMessage(), "\n";
    }
    try {
        $t->transliterate('abc', $s, $e);
    } catch (ValueError $ex) {
        echo $ex->getMessage(), "\n";
    }
}
try {
    Transliterator::create('Latin-Greek', 5);
} catch (ValueError $ex) {
    echo $ex->getMessage(), "\n";
}
try {
    transliterator_transliterate([], 'x');
} catch (TypeError $ex) {
    echo $ex->getMessage(), "\n";
}
try {
    new Transliterator();
} catch (Error $ex) {
    echo get_class($ex), ': ', $ex->getMessage(), "\n";
}
try {
    $t->id = 'x';
} catch (Error $ex) {
    echo $ex->getMessage(), "\n";
}

ini_set('intl.use_exceptions', 1);
try {
    transliterator_transliterate('no such id', 'x');
} catch (IntlException $ex) {
    echo $ex->getMessage(), "\n";
}

class MyTrans extends Transliterator
{
    public readonly string $id;

    public static function make(): static
    {
        $t = (new ReflectionClass(static::class))->newInstanceWithoutConstructor();
        $t->id = 'made';
        return $t;
    }
}
$m = MyTrans::make();
var_dump($m->id);
try {
    $m->transliterate('x');
} catch (Error $ex) {
    echo $ex->getMessage(), "\n";
}

// a failed create frees its object, so the next one reuses the handle
$before = spl_object_id(new stdClass);
Transliterator::create('no such id');
transliterator_transliterate('Latin-Greek', 'x');
var_dump(spl_object_id(new stdClass) === $before);
