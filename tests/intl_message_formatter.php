<?php
// MessageFormatter and the msgfmt_* functions

$m = new MessageFormatter('en_US', '{0} has {1,number,integer} items costing {2,number} each');
var_dump($m->format(['Ann', 1234, 2.5]), msgfmt_format($m, ['Bob', '7', '3.25']));
var_dump($m->getPattern(), $m->getLocale());
var_dump($m->parse('Ann has 1,234 items costing 2.5 each'));
var_dump($m->parse('nothing'), $m->getErrorCode(), $m->getErrorMessage(), intl_get_error_message());

$n = new MessageFormatter('en', '{name} bought {count, plural, =0{nothing} one{# thing} other{# things}} and is {g, select, f{she} m{he} other{they}}');
foreach ([0, 1, 5] as $c) var_dump($n->format(['name' => 'Kim', 'count' => $c, 'g' => 'f']));
var_dump($n->format(['name' => 'Kim', 'count' => 2, 'g' => 'x', 'extra' => [1]]), $n->getErrorMessage());
var_dump($n->format(['name' => "\xff", 'count' => 2, 'g' => 'x']), $n->getErrorMessage());
var_dump($n->format([-1 => 'a']), $n->getErrorMessage());

// arguments the pattern doesn't name are formatted as what they are
$x = new MessageFormatter('en_US', '{0} {1} {2} {3} {4}');
var_dump($x->format([1.5, true, null, 'str', new class { function __toString(): string { return 'obj'; } }]));
var_dump(MessageFormatter::formatMessage('en_US', '{0,number,percent}', [0.25]));
var_dump(msgfmt_format_message('en_US', '{0} and {1}', ['a', 'b']));
var_dump(MessageFormatter::parseMessage('en_US', '{0,number,integer} apples', '42 apples'));
var_dump(msgfmt_parse_message('en_US', '{0}-{1}', 'x-y'));

// errors
var_dump(MessageFormatter::formatMessage('en_US', 'bad {0', [1]), intl_get_error_code(), intl_get_error_message());
var_dump(msgfmt_create('en_US', 'bad {0'), intl_get_error_message());
try {
    new MessageFormatter('en_US', 'bad {0');
} catch (IntlException $e) {
    echo $e->getMessage(), "\n";
}
var_dump(msgfmt_create('en_US', "\xff"), intl_get_error_message());
var_dump(msgfmt_create(str_repeat('a', 200), 'x'), intl_get_error_message());
$t = new MessageFormatter('en_US', '{a,number} {a,date}');
var_dump($t->format(['a' => 1]), $t->getErrorMessage());
$d = new MessageFormatter('en_US', '{0,date}');
var_dump($d->format(['nope']), $d->getErrorMessage());

$p = new MessageFormatter('en_US', '{0}');
var_dump($p->setPattern('{0} and {1}'), $p->getPattern(), $p->format(['a', 'b']));
$q = clone $p;
var_dump($q->format(['c', 'd']), $q->getPattern());
// a pattern ICU refuses leaves the formatter unusable (php crashes on it)
var_dump($p->setPattern('{0'), $p->getErrorCode(), $p->getErrorMessage(), $p->getPattern());

class MyFormatter extends MessageFormatter {
    public function __construct() {}
}
$e = new MyFormatter();
try {
    $e->format([]);
} catch (Error $ex) {
    echo $ex->getMessage(), "\n";
}
try {
    clone $e;
} catch (Error $ex) {
    echo $ex->getMessage(), "\n";
}
