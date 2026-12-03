<?php
// Spoofchecker, ported from php's spoofchecker/spoofchecker_main.cpp

foreach (['SINGLE_SCRIPT_CONFUSABLE', 'MIXED_SCRIPT_CONFUSABLE', 'WHOLE_SCRIPT_CONFUSABLE', 'ANY_CASE', 'SINGLE_SCRIPT', 'INVISIBLE', 'CHAR_LIMIT', 'ASCII', 'HIGHLY_RESTRICTIVE', 'MODERATELY_RESTRICTIVE', 'MINIMALLY_RESTRICTIVE', 'UNRESTRICTIVE', 'SINGLE_SCRIPT_RESTRICTIVE', 'MIXED_NUMBERS', 'HIDDEN_OVERLAY', 'IGNORE_SPACE', 'CASE_INSENSITIVE', 'ADD_CASE_MAPPINGS', 'LTR', 'RTL'] as $c) {
    echo $c, ' = ', constant("Spoofchecker::$c"), "\n";
}

$x = new Spoofchecker();
$code = 'untouched';
var_dump($x->isSuspicious("paypal", $code), $code);
var_dump($x->isSuspicious("\u{041F}aypal.com", $code), $code !== 0);
var_dump($x->areConfusable("google.com", "goog1e.com", $code), $code !== 0);
var_dump($x->areConfusable("abc", "xyz", $code), $code);
var_dump($x->getSkeleton("abc"), $x->getSkeleton(""));
var_dump($x->getBidiSkeleton(Spoofchecker::LTR, "abc"), $x->areBidiConfusable(Spoofchecker::RTL, "abc", "abc", $code), $code !== 0);

$x->setChecks(Spoofchecker::INVISIBLE);
var_dump($x->isSuspicious("a\u{301}\u{301}"));
$x->setRestrictionLevel(Spoofchecker::ASCII);
$x->setChecks(Spoofchecker::CHAR_LIMIT);
$x->setAllowedChars('[a-z]');
var_dump($x->isSuspicious("abc"), $x->isSuspicious("abcé"));
$x->setAllowedChars('[a-z ]', Spoofchecker::IGNORE_SPACE | Spoofchecker::CASE_INSENSITIVE);
var_dump($x->isSuspicious("ABC"));
$x->setAllowedLocales('en_US');

$y = clone $x;
var_dump($y->isSuspicious("abc"));

foreach ([fn() => $x->setRestrictionLevel(5), fn() => $x->setAllowedChars('abc'), fn() => $x->setAllowedChars(''), fn() => $x->setAllowedChars('[a]', 99), fn() => $x->setAllowedChars('[a'), fn() => $x->getBidiSkeleton(7, 'a'), fn() => $x->areBidiConfusable(3, 'a', 'b')] as $f) {
    try {
        $f();
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
}

class Holder { public string $s = ''; }
$h = new Holder;
$x->isSuspicious("abc", $h->s);
var_dump($h);

try {
    $x->__construct();
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
class Unbuilt extends Spoofchecker { public function __construct() {} }
try {
    (new Unbuilt)->isSuspicious('a');
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    clone new Unbuilt;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
