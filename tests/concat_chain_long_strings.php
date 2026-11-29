<?php
// a long concatenation of large strings grows its temporary in place: the
// string block is remapped rather than copied on every link, as php's huge
// blocks grow, so the chain runs in linear time and peaks near the result's
// size (copying took about 4 seconds for these on a debug build)
$kb = str_repeat('x', 1024);
$n = 12000;
$code = 'return function ($a, $b) { return $a' . str_repeat(' . $a', $n - 1) . ' . $b; };';
$f = eval($code);
$interp = eval('return function ($a) { return "' . str_repeat('{$a}-', 4000) . '"; };');
$start = microtime(true);
$s = $f($kb, "end");
$t = $interp($kb);
$u = '';
for ($i = 0; $i < 3000; $i++) $u = $u . $kb . $i;
$elapsed = microtime(true) - $start;
echo strlen($s), " ", substr($s, -5), " ", md5($s), "\n";
echo strlen($t), " ", md5($t), "\n";
echo strlen($u), " ", md5($u), "\n";
echo $elapsed < 2.0 ? "fast\n" : "slow: $elapsed\n";
unset($s, $t, $u);
memory_reset_peak_usage();
$base = memory_get_usage();
$s = $f($kb, "!");
$grown = memory_get_peak_usage() - $base;
echo $grown < 2 * strlen($s) ? "peak near the result\n" : "peak $grown for " . strlen($s) . "\n";
