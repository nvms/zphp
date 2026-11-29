<?php
// declarations and calls with more parameters and arguments than fit a byte
$n = 300;
$params = fn(int $count, string $default = '', bool $typed = false) => implode(', ', array_map(fn($i) => ($typed ? 'int ' : '') . "\$p$i" . ($default !== '' ? " = $default$i" : ''), range(1, $count)));
$args = fn(int $count, int $base = 1000) => implode(', ', range($base + 1, $base + $count));

eval("function req({$params($n)}) { return func_num_args() . ': ' . \$p1 . ' ' . \$p255 . ' ' . \$p256 . ' ' . \$p300; }");
eval("function opt({$params($n, '-')}) { return func_num_args() . ': ' . \$p1 . ' ' . \$p255 . ' ' . \$p256 . ' ' . \$p300; }");
eval("function typed({$params($n, '', true)}) { return array_sum(func_get_args()); }");
eval("function rest({$params(260)}, ...\$more) { return count(func_get_args()) . ' ' . count(\$more) . ' ' . json_encode(array_slice(\$more, -2, 2, true)); }");
eval("function &refs({$params(270)}, &\$r271, &...\$rs) { \$r271 .= '!'; foreach (\$rs as &\$v) \$v .= '?'; static \$k = 0; return \$k; }");
eval("function gen({$params($n, '-')}) { yield \$p1; yield \$p300; }");

echo req(...range(1, $n)), "\n";
eval("echo req({$args($n)}), \"\\n\";");
echo opt(), "\n";
echo opt(1, 2, 3), "\n";
eval("echo opt({$args(256)}), \"\\n\";");
echo opt(p300: 'named300', p256: 'named256'), "\n";
echo opt(...range(1, 255), p300: 'x'), "\n";
echo opt(...['p256' => 'k256', 'p1' => 'k1']), "\n";
echo typed(...range(1, $n)), "\n";
try { typed(...range(1, 299), p300: 'nope'); } catch (TypeError $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
try { eval("typed({$args(299)}, 'nope');"); } catch (TypeError $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
try { req(1, 2); } catch (ArgumentCountError $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
try { req(...range(1, 299)); } catch (ArgumentCountError $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
try { opt(p301: 1); } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
try { opt(...range(1, 280), p270: 1); } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
echo rest(...range(1, 320)), "\n";
echo rest(...range(1, 260), x: 1, y: 2), "\n";
eval("echo rest({$args(400)}), \"\\n\";");
eval('function refs_caller() { $vars = array_fill(1, 280, "v"); refs(' . implode(', ', array_map(fn($i) => "\$vars[$i]", range(1, 280))) . '); return $vars; }');
echo implode('', array_slice(refs_caller(), 265, 15)), "\n";
foreach (gen(...range(1, $n)) as $v) echo $v, ' ';
echo "\n";

echo "-- methods\n";
eval("class M {
    public \$seen;
    function __construct({$params($n, '-')}) { \$this->seen = func_num_args() . ' ' . \$p300; }
    function inst({$params($n, '-')}) { return func_num_args() . ' ' . \$p1 . ' ' . \$p300; }
    static function stat({$params($n, '-')}) { return static::class . ' ' . func_num_args() . ' ' . \$p300; }
    function __call(\$name, \$a) { return \$name . ' ' . count(\$a) . ' ' . \$a[299]; }
    static function __callStatic(\$name, \$a) { return \$name . ' ' . count(\$a) . ' ' . \$a[299]; }
}
class N extends M {
    function inst({$params($n, '-')}) { return 'N ' . parent::inst(...func_get_args()); }
    static function stat({$params($n, '-')}) { return 'N ' . parent::stat(...func_get_args()); }
}
interface I { function wide({$params($n)}); }
class W implements I { function wide({$params($n)}, \$extra = 0) { return \$p300; } }");
$m = new M(...range(1, $n));
echo $m->seen, "\n";
echo (new N(p300: 'ctor named'))->seen, "\n";
eval("echo (new M({$args($n)}))->seen, \"\\n\";");
echo $m->inst(...range(1, $n)), "\n";
echo (new N)->inst(...range(1, $n)), "\n";
echo N::stat(...range(1, $n)), "\n";
echo M::stat(p300: 'named'), "\n";
echo $m?->inst(p300: 'nullsafe'), "\n";
echo $m->missing(...range(1, $n)), "\n";
echo M::missingStatic(...range(1, $n)), "\n";
echo (new W)->wide(...range(1, $n)), "\n";
eval("echo \$m->inst({$args($n)}), \"\\n\";");
eval("echo M::stat({$args($n)}), \"\\n\";");

echo "-- closures and callables\n";
eval("\$c = function ({$params($n, '-')}) use (\$n) { return func_num_args() . ' ' . \$p300 . ' ' . \$n; };");
eval("\$a = fn({$params($n, '-')}) => \$p1 . ' ' . \$p300;");
echo $c(...range(1, $n)), "\n";
echo $c(p300: 'closure named'), "\n";
echo $a(...range(1, $n)), "\n";
echo call_user_func_array('opt', range(1, $n)), "\n";
echo call_user_func_array([$m, 'inst'], range(1, $n)), "\n";
echo call_user_func_array('M::stat', ['p300' => 'cufa named']), "\n";
echo call_user_func('req', ...range(1, $n)), "\n";
$f = opt(...);
echo $f(...range(1, $n)), "\n";
$s = M::stat(...);
echo $s(...range(1, $n)), "\n";
$cl = Closure::fromCallable([$m, 'inst']);
echo $cl(...range(1, $n)), "\n";
echo implode(',', array_map(fn(...$x) => count($x), [1], ...array_fill(0, 299, [2]))), "\n";
echo max(...range(1, $n)), ' ', count(array_merge(...array_fill(0, $n, [1]))), "\n";
echo strlen(sprintf(str_repeat('%d', $n), ...range(1, $n))), "\n";

echo "-- reflection\n";
$r = new ReflectionFunction('opt');
echo $r->getNumberOfParameters(), ' ', $r->getNumberOfRequiredParameters(), "\n";
$p = $r->getParameters()[299];
echo $p->getName(), ' ', $p->getPosition(), ' ', var_export($p->isOptional(), true), ' ', $p->getDefaultValue(), "\n";
$r = new ReflectionFunction('req');
echo $r->getNumberOfParameters(), ' ', $r->getNumberOfRequiredParameters(), "\n";
$r = new ReflectionFunction('rest');
echo $r->getNumberOfParameters(), ' ', $r->getNumberOfRequiredParameters(), ' ', var_export($r->isVariadic(), true), "\n";
$r = new ReflectionMethod('M', 'stat');
echo $r->getNumberOfParameters(), ' ', $r->getParameters()[257]->getName(), "\n";
echo (new ReflectionFunction($c))->getNumberOfParameters(), "\n";
echo (new ReflectionMethod('W', 'wide'))->getNumberOfParameters(), "\n";
echo count((new ReflectionFunction('refs'))->getParameters()), ' ', var_export((new ReflectionFunction('refs'))->getParameters()[270]->isPassedByReference(), true), "\n";

echo "-- traces\n";
eval("function thrower({$params($n)}) { throw new Exception('deep'); }");
try { thrower(...range(1, $n)); } catch (Exception $e) { echo count($e->getTrace()[0]['args']), "\n"; }
eval("function backtrace({$params($n, '-')}) { return debug_backtrace()[0]; }");
$bt = backtrace(...range(1, $n));
echo $bt['function'], ' ', count($bt['args']), ' ', $bt['args'][299], "\n";

echo "-- signatures\n";
try {
    eval("interface J { function g({$params($n)}); } class K implements J { function g({$params(299)}) {} }");
} catch (Error $e) { echo get_class($e), "\n"; }
