<?php
// BcMath\Number as bcmath.c defines it: argument parsing of its methods,
// the scales its operations pick, operators and comparisons with other
// types, casts, serialization and the readonly properties
use BcMath\Number;

function attempt(string $label, callable $f): void
{
    try {
        $r = $f();
        echo $label, ': ', is_object($r) ? get_class($r) . '(' . $r . ', ' . $r->scale . ')' : var_export($r, true), "\n";
    } catch (Throwable $e) {
        echo $label, ': ', $e::class, ': ', $e->getMessage(), "\n";
    }
}

$n = new Number('100.0000');
foreach (['add', 'sub', 'mul', 'div', 'mod', 'pow', 'compare'] as $m) {
    attempt("$m array", fn() => $n->$m([]));
    attempt("$m object", fn() => $n->$m(new stdClass()));
    attempt("$m bad string", fn() => $n->$m('1x'));
    attempt("$m float", fn() => $n->$m(2.0));
    attempt("$m bool", fn() => $n->$m(true));
    attempt("$m scale array", fn() => $n->$m(1, []));
    attempt("$m scale -1", fn() => $n->$m(1, -1));
    attempt("$m scale string", fn() => $n->$m(3, '2'));
    attempt("$m scale bad", fn() => $n->$m(3, 'x'));
    attempt("$m stringable", fn() => $n->$m(new class { function __toString(): string { return '4.5'; } }));
}
attempt('construct array', fn() => new Number([]));
attempt('construct bad', fn() => new Number('1.2.3'));
attempt('construct twice', fn() => $n->__construct(5));
attempt('construct empty', fn() => new Number(''));
attempt('construct dot', fn() => new Number('.'));
attempt('construct trailing', fn() => new Number('-0012.3400'));
attempt('construct min', fn() => new Number(PHP_INT_MIN));
attempt('powmod', fn() => (new Number('3'))->powmod(4, 5));
attempt('powmod scale', fn() => (new Number('3'))->powmod('4', new Number('5'), 3));
attempt('powmod frac base', fn() => (new Number('3.5'))->powmod(4, 5));
attempt('powmod frac exp', fn() => $n->powmod('4.5', 5));
attempt('powmod neg exp', fn() => $n->powmod(-1, 5));
attempt('powmod frac mod', fn() => $n->powmod(1, '5.5'));
attempt('powmod zero mod', fn() => $n->powmod(1, 0));
attempt('powmod arg2', fn() => $n->powmod(1, []));
attempt('sqrt', fn() => (new Number('2'))->sqrt());
attempt('sqrt scale', fn() => (new Number('2.00'))->sqrt(3));
attempt('sqrt exact', fn() => (new Number('16.0000'))->sqrt());
attempt('sqrt negative', fn() => (new Number('-2'))->sqrt());
attempt('sqrt bad scale', fn() => $n->sqrt(-1));
attempt('pow frac', fn() => $n->pow('1.5'));
attempt('pow large', fn() => $n->pow('99999999999999999999'));
attempt('pow neg zero', fn() => (new Number('0'))->pow(-1));
attempt('pow neg', fn() => (new Number('0.01'))->pow(-2));
attempt('pow neg scale', fn() => (new Number('-0.40'))->pow(-1));
attempt('pow scale', fn() => (new Number('1.5'))->pow(3));
attempt('div', fn() => (new Number('1'))->div(3));
attempt('div exact', fn() => (new Number('1.50'))->div(2));
attempt('div zero', fn() => $n->div('0.0'));
attempt('mod zero', fn() => $n->mod(0));
attempt('divmod', fn() => implode(' ', array_map(fn($x) => "$x/{$x->scale}", (new Number('-7.50'))->divmod('2.2'))));
attempt('divmod scale', fn() => implode(' ', (new Number('10'))->divmod(3, 4)));
attempt('divmod zero', fn() => $n->divmod(0));
attempt('mul scale', fn() => (new Number('1.25'))->mul('0.5'));
attempt('add zero sign', fn() => (new Number('-0.001'))->add(0, 2));
attempt('compare scale', fn() => (new Number('1.001'))->compare('1.002', 2));
attempt('compare zeros', fn() => (new Number('-0.001'))->compare('0.001', 2));
attempt('floor', fn() => (new Number('-1.5'))->floor());
attempt('ceil', fn() => (new Number('-0.5'))->ceil());
attempt('round', fn() => (new Number('1.255'))->round(2));
attempt('round mode', fn() => (new Number('-2.5'))->round(0, RoundingMode::HalfEven));
attempt('round neg', fn() => (new Number('1250'))->round(-2, RoundingMode::HalfOdd));
attempt('round pad', fn() => (new Number('1.5'))->round(4));
attempt('round bad mode', fn() => $n->round(0, 1));
attempt('round bad precision', fn() => $n->round(PHP_INT_MAX));
attempt('round float precision', fn() => $n->round(1.0));

// operators: the scale rules of the methods, strings and ints on either side
$a = new Number('1.25');
foreach ([[$a, 2], [3, $a], [$a, '0.5'], ['10', $a], [$a, $a], [$a, -3]] as [$x, $y]) {
    attempt('+', fn() => $x + $y);
    attempt('-', fn() => $x - $y);
    attempt('*', fn() => $x * $y);
    attempt('/', fn() => $x / $y);
    attempt('%', fn() => $x % $y);
    attempt('**', fn() => $x ** (is_object($y) ? 2 : $y));
}
attempt('neg', fn() => -$a);
attempt('neg zero', fn() => -new Number('0.00'));
attempt('left bad', fn() => 'x' + $a);
attempt('right bad', fn() => $a * 'x');
attempt('array', fn() => $a + []);
attempt('null', fn() => $a + null);
attempt('float', fn() => $a + 1.5);
attempt('true', fn() => $a + true);
attempt('object', fn() => $a + new stdClass());
attempt('pow frac', fn() => $a ** '0.5');
attempt('pow large', fn() => $a ** '99999999999999999999');
attempt('pow zero', fn() => new Number(0) ** -1);
attempt('div zero', fn() => $a / 0);
attempt('mod zero', fn() => $a % '0');
attempt('concat', fn() => $a . 'x');
attempt('bitwise', fn() => $a | 1);
$c = new Number('5');
$c++;
attempt('increment', fn() => $c);
$c -= '0.5';
attempt('compound', fn() => $c);

foreach ([new Number('1.250'), '1.25', 1, '1.2500000001', 'x', [], null, true, false, new stdClass(), 1.25] as $other) {
    $shown = is_object($other) ? get_class($other) : var_export($other, true);
    echo $shown, ': ', var_export($a == $other, true), ' ', var_export($a < $other, true), ' ', var_export($a > $other, true), ' ', var_export($other <=> $a, true), "\n";
}
$list = [new Number('3'), new Number('-1.5'), new Number('2'), new Number('0.001')];
sort($list);
echo implode(' ', $list), ' ', max($list), "\n";

// casts and conversions
foreach (['0', '0.000', '-0.0', '0.001', '-3'] as $v) {
    $x = new Number($v);
    var_dump((bool) $x, (string) $x, (array) $x, !$x, isset($x->scale));
}
var_dump(new Number('-0.50'));
var_dump(serialize(new Number('-12.3400')), unserialize(serialize(new Number('-12.3400'))));
attempt('unserialize twice', fn() => $n->__unserialize(['value' => '5']));
foreach (['O:13:"BcMath\Number":1:{s:5:"value";s:1:"a";}', 'O:13:"BcMath\Number":1:{s:5:"value";s:0:"";}', 'O:13:"BcMath\Number":0:{}', 'O:13:"BcMath\Number":1:{s:5:"value";i:1;}'] as $s) {
    attempt('unserialize', fn() => unserialize($s));
}
$copy = clone $a;
attempt('clone', fn() => $copy->add(1));
attempt('write', function () use ($a) { $a->value = '2'; });
attempt('unset', function () use ($a) { unset($a->scale); });
attempt('dynamic', function () use ($a) { $a->other = 1; });
$ref = &$a->value;
var_dump($ref);
echo json_encode(new Number('2.50')), "\n";
var_export(new Number('7'));
echo "\n";
