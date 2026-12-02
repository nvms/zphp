<?php
// the bc* functions refuse what php's bc_str2num refuses ("is not
// well-formed"), check every scale and precision, and raise php's errors for
// zero divisors, fractional exponents and negative roots
function attempt(string $label, callable $f): void
{
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo $label, ': ', $e::class, ': ', $e->getMessage(), "\n";
    }
}

$malformed = ['--1', ' 1', '1 ', '1-', '+-1', '1e5', '0x1A', '1.2.3', "1\0", 'abc', '1.', '.5', '-.5', '+.5', '', '-', '+', '.', '-0', '00012.3400'];
foreach ($malformed as $s) {
    $shown = json_encode($s);
    attempt("bcadd $shown", fn() => bcadd($s, '1', 2));
    attempt("bcadd2 $shown", fn() => bcadd('1', $s, 2));
    attempt("bccomp $shown", fn() => bccomp($s, '0', 1));
    attempt("bcfloor $shown", fn() => bcfloor($s));
    attempt("bcround $shown", fn() => bcround($s, 1));
}

foreach (['bcadd', 'bcsub', 'bcmul', 'bcdiv', 'bcmod', 'bcpow', 'bccomp', 'bcdivmod'] as $f) {
    attempt("$f scale -1", fn() => $f('1', '2', -1));
    attempt("$f scale max", fn() => $f('1', '2', 2147483648));
    attempt("$f arg1", fn() => $f('x', '2'));
    attempt("$f arg2", fn() => $f('2', 'y'));
}
attempt('bcsqrt scale', fn() => bcsqrt('4', -2));
attempt('bcsqrt negative', fn() => bcsqrt('-4'));
attempt('bcsqrt negative zero', fn() => bcsqrt('-0.000', 3));
attempt('bcpowmod scale', fn() => bcpowmod('1', '2', '3', -9));
attempt('bcscale', fn() => bcscale(-1));
attempt('bcscale big', fn() => bcscale(PHP_INT_MAX));
attempt('bcround precision', fn() => bcround('1.5', 2147483648));
attempt('bcround min', fn() => bcround('12345.5', PHP_INT_MIN + 1));
attempt('bcround mode', fn() => bcround('1.5', 0, 3));

attempt('div zero', fn() => bcdiv('1', '0.000'));
attempt('mod zero', fn() => bcmod('1', '-0'));
attempt('divmod zero', fn() => bcdivmod('1', '0'));
attempt('pow neg zero', fn() => bcpow('0.00', '-2'));
attempt('pow frac', fn() => bcpow('2', '1.5'));
attempt('pow frac zero', fn() => bcpow('2', '1.0'));
attempt('pow large', fn() => bcpow('2', '99999999999999999999'));
attempt('powmod frac base', fn() => bcpowmod('1.5', '2', '3'));
attempt('powmod frac exp', fn() => bcpowmod('2', '2.5', '3'));
attempt('powmod neg exp', fn() => bcpowmod('2', '-2', '3'));
attempt('powmod frac mod', fn() => bcpowmod('2', '2', '3.5'));
attempt('powmod zero mod', fn() => bcpowmod('2', '2', '0'));
attempt('powmod mod 1', fn() => bcpowmod('5', '3', '1', 4));
attempt('powmod mod -1', fn() => bcpowmod('5', '3', '-1'));
attempt('powmod trailing', fn() => bcpowmod('5.000', '3.0', '7.00', 2));

// the sign of a zero result never shows
foreach ([['-0.001', '0'], ['-15', '14.14'], ['-0.01', '-0.01']] as [$x, $y]) {
    var_dump(bcadd($x, $y), bcsub($x, '0'), bcmul($x, $y), bcdiv($x, '1000'), bcmod($x, '1'), bcround($x, 1));
}

// the scale ini, bcscale() and ini_set
var_dump(bcscale(), bcscale(3), bcadd('1', '2'), ini_get('bcmath.scale'));
var_dump(ini_set('bcmath.scale', '5'), bcscale(), bcdiv('1', '3'));
var_dump(ini_set('bcmath.scale', '-1'), ini_get('bcmath.scale'), bcscale());
var_dump(ini_set('bcmath.scale', '2147483648'), bcscale());
var_dump(ini_set('bcmath.scale', '0x10'), bcscale());
ini_restore('bcmath.scale');
var_dump(bcscale(), bcsqrt('2'));
