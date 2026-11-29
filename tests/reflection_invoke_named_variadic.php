<?php
// reflection's invokers hand names no parameter takes to the variadic, and
// place named arguments for a built-in after the positional ones
#[Attribute]
class A { function __construct(public $first, ...$rest) { echo "A "; var_dump($first, $rest); } }
#[A(1, k: 2, j: 3)]
function decorated() {}
class P {
    function __construct(...$a) { echo "ctor "; var_dump($a); }
    function m($x, ...$a) { var_dump($x, $a); }
    static function s(...$a) { var_dump($a); }
    static function ints(int ...$n) { var_dump($n); }
}
function plain($a, $b = 2) { var_dump([$a, $b]); }
function show(callable $f) { try { $f(); } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; } }

$o = new P;
$s = new ReflectionMethod('P', 's');
$s->invoke(null, 1, x: 1);
$s->invokeArgs(null, [1, 'x' => 1]);
$s->invoke(null, ...[1, 2], x: 1, y: 2);
(new ReflectionMethod('P', 'm'))->invoke($o, 1, 2, k: 3);
(new ReflectionMethod('P', 'm'))->invokeArgs($o, ['k' => 3, 'x' => 0]);
(new ReflectionMethod('P', 'ints'))->invoke(null, 1, k: '5');
(new ReflectionFunction(fn(...$a) => var_dump($a)))->invoke(1, x: 1);
(new ReflectionFunction(fn(...$a) => var_dump($a)))->invokeArgs([1, 'x' => 1]);
$g = function (...$a) { yield $a; };
var_dump((new ReflectionFunction($g))->invoke(1, k: 2)->current());
(new ReflectionFunction(Closure::fromCallable('P::s')))->invoke(3, z: 4);
$cl = function (...$a) { var_dump($a); };
(new ReflectionMethod($cl, '__invoke'))->invoke($cl, 1, q: 2);
(new ReflectionFunction('decorated'))->getAttributes()[0]->newInstance();
(new ReflectionClass('P'))->newInstance(1, k: 2);
(new ReflectionClass('P'))->newInstanceArgs([1, 'k' => 2]);
show(fn() => (new ReflectionFunction('plain'))->invoke(1, k: 2));
(new ReflectionFunction('plain'))->invoke(b: 5, a: 1);
echo "-- built-ins\n";
var_dump((new ReflectionFunction('str_pad'))->invoke('x', 5, pad_type: STR_PAD_LEFT));
var_dump((new ReflectionFunction('str_pad'))->invoke('x', 5, pad_type: STR_PAD_LEFT, pad_string: '-'));
var_dump((new ReflectionFunction('str_pad'))->invokeArgs(['x', 5, 'pad_type' => STR_PAD_LEFT]));
var_dump((new ReflectionMethod('DateTime', 'createFromFormat'))->invoke(null, 'Y-m-d', datetime: '2020-01-02')->format('Y'));
show(fn() => (new ReflectionFunction('printf'))->invoke('%s-%s', 'a', values: 'b'));
show(fn() => (new ReflectionFunction('str_pad'))->invoke('x', 5, string: 'y'));
show(fn() => (new ReflectionFunction('str_pad'))->invoke('x', nope: 1));
