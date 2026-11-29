<?php
function f($a, $b = 'B', ...$rest) { var_dump(func_get_args(), $rest); }
function g($a, $b = 'B', $x = 'X') { var_dump([$a, $b, $x]); }
class C {
    public function __construct(...$args) { echo "ctor "; var_dump($args); }
    public static function s(...$args) { var_dump($args); }
    public static function t($a, $x = 'X') { var_dump([$a, $x]); }
    public function m(...$args) { var_dump($args); }
    public function n($a, $x = 'X') { var_dump([$a, $x]); }
    public static function __callStatic($n, $a) { echo "cs $n "; var_dump($a); }
    public function __call($n, $a) { echo "c $n "; var_dump($a); }
}
class D extends C {
    public function __construct(...$args) { parent::__construct(...$args, y: 2); }
    public static function s(...$args) { parent::s(...$args, x: 1); }
    public function m(...$args) { parent::m(...$args, x: 1); }
    public function self_call() { self::s(...[1], z: 3); static::t(...[1], x: 4); }
}
$args = [1, 2];
echo "-- static\n"; C::s(...$args, x: 1);
C::t(...[1], x: 9);
echo "-- dynamic class\n"; $c = 'C'; $c::s(...$args, x: 1);
echo "-- dynamic method\n"; $m = 's'; C::$m(...$args, x: 1);
echo "-- instance\n"; $o = new C; $o->m(...$args, x: 1);
$o->n(...[1], x: 5);
$mm = 'm'; $o->$mm(...$args, x: 1);
echo "-- nullsafe\n"; $o?->m(...$args, x: 1);
echo "-- function\n"; f(...$args, x: 1); g(...[1], x: 2);
echo "-- closure\n"; $cl = function (...$a) { var_dump($a); }; $cl(...$args, x: 1);
$fn = fn($a, $x = 'X') => var_dump([$a, $x]); $fn(...[1], x: 3);
echo "-- new\n"; new C(...$args, x: 1);
$cn = 'C'; new $cn(...$args, x: 1);
echo "-- parent\n"; $d = new D(...$args); D::s(...$args); $d->m(...$args); $d->self_call();
echo "-- callable string\n"; $s = 'C::s'; $s(...$args, x: 1);
$fs = 'f'; $fs(...$args, x: 1);
echo "-- callable array\n"; $a1 = ['C', 's']; $a1(...$args, x: 1);
$a2 = [$o, 'm']; $a2(...$args, x: 1);
echo "-- call_user_func_array\n"; call_user_func_array('C::s', [1, 2, 'x' => 1]);
call_user_func_array([$o, 'm'], [1, 2, 'x' => 1]);
call_user_func('C::s', ...$args, x: 1);
echo "-- fcc\n"; $fc = C::s(...); $fc(...$args, x: 1);
$fc2 = $o->m(...); $fc2(...$args, x: 1);
$fc3 = f(...); $fc3(...$args, x: 1);
$fc4 = strlen(...);
echo "-- magic\n"; C::nope(...$args, x: 1); $o->nope(...$args, x: 1);
echo "-- string spread keys\n"; C::s(...['a' => 1], x: 1); C::s(...[1, 'k' => 2], x: 1);
echo "-- traversable\n"; C::s(...new ArrayIterator([1, 2]), x: 1);
echo "-- native\n"; var_dump(str_pad(...['x', 5], pad_type: STR_PAD_LEFT, pad_string: '-'));
try { C::t(...[1, 2], x: 3); } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
try { g(...[1, 2, 3], x: 3); } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
echo "-- errors\n";
function show(callable $f) { try { $f(); } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; } }
show(fn() => C::t(...[1], y: 2));
show(fn() => C::t(...['x' => 1], x: 2));
show(fn() => C::t(...[], x: 2));
show(fn() => new C2(...[1], c: 3));
show(fn() => new C2(...[], b: 3));
show(fn() => new C2(...['a' => 1]));
class C2 { function __construct($a, $b = 'b', $c = 'c') { var_dump([$a, $b, $c]); } }
show(fn() => new C2(...[1], c: 3));
show(fn() => new C2(...[1, 2, 3], b: 3));
echo "-- typed variadic\n";
class T {
    static function ints(int ...$n) { var_dump($n); }
    static function refs(&...$r) { foreach ($r as &$v) $v .= '!'; }
    static function gen(...$a) { yield from $a; }
    static function defs($a, $b = 'B', $c = 'C', ...$rest) { var_dump([$a, $b, $c, $rest]); }
}
T::ints(...[1, '2'], k: '3');
$p = 'p'; $q = 'q';
T::refs(...[], one: $p, two: $q);
var_dump($p, $q);
foreach (T::gen(...[1], k: 2) as $k => $v) echo "$k => $v\n";
T::defs(...[1], c: 3, z: 9);
T::defs(...['a' => 1], b: 2);
echo "-- hidden methods\n";
class H {
    private static function priv(...$a) { var_dump($a); }
    public static function __callStatic($n, $a) { echo "callStatic $n "; var_dump($a); }
    public function __call($n, $a) { echo "call $n "; var_dump($a); }
    public function inside() { self::priv(...[1], x: 2); H::missing(...[1], x: 2); }
}
H::priv(...[1], x: 2);
H::missing(...[1], x: 2);
(new H)->inside();
class H2 extends H { public function run() { parent::priv(...[1], x: 2); static::other(...[1], y: 3); } }
(new H2)->run();
echo "-- native statics\n";
var_dump(DateTime::createFromFormat(...['Y-m-d'], datetime: '2020-02-03')->format('Y-m-d'));
$cls = 'DateTime'; var_dump($cls::createFromFormat(...['Y-m-d'], datetime: '2021-02-03')->format('Y-m-d'));
var_dump((new ArrayObject(...[[3, 1]], flags: ArrayObject::ARRAY_AS_PROPS))->getFlags());
