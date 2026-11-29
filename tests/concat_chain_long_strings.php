<?php
// a long concatenation of large strings grows its temporary in place (the
// block is remapped, or grown into whole chunks on windows) rather than
// copied on every link, as php's huge blocks grow, so the peak stays near
// the result's size
$kb = str_repeat('x', 1024);
function chain(int $n)
{
    return eval('return function ($a, $b) { return $a' . str_repeat(' . $a', $n - 1) . ' . $b; };');
}
$f = chain(12000);
$interp = eval('return function ($a) { return "' . str_repeat('{$a}-', 4000) . '"; };');
$s = $f($kb, "end");
$t = $interp($kb);
$u = '';
for ($i = 0; $i < 3000; $i++) $u = $u . $kb . $i;
echo strlen($s), " ", substr($s, -5), " ", md5($s), "\n";
echo strlen($t), " ", md5($t), "\n";
echo strlen($u), " ", md5($u), "\n";
unset($s, $t, $u);

memory_reset_peak_usage();
$base = memory_get_usage();
$s = $f($kb, "!");
$grown = memory_get_peak_usage() - $base;
echo $grown < 2 * strlen($s) ? "peak near the result\n" : "peak $grown for " . strlen($s) . "\n";
