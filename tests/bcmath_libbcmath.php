<?php
// libbcmath's arithmetic digit for digit: division (one-word and multi-word
// divisors, powers of ten), modulo, powers with negative exponents, square
// roots, powmod, comparisons at a scale, and every rounding mode, over
// numbers of many lengths and scales
mt_srand(11);
function num(int $int, int $frac): string
{
    $s = mt_rand(0, 3) === 0 ? '-' : '';
    $s .= (string) mt_rand(1, 9);
    for ($i = 1; $i < $int; $i++) $s .= mt_rand(0, 9);
    if ($frac > 0) {
        $s .= '.';
        for ($i = 0; $i < $frac; $i++) $s .= mt_rand(0, 9);
    }
    return $s;
}
$shapes = [[1, 0], [1, 3], [3, 1], [8, 0], [9, 2], [16, 8], [17, 0], [30, 12], [70, 5], [2, 40]];
$lines = [];
foreach ($shapes as [$i1, $f1]) {
    foreach ($shapes as [$i2, $f2]) {
        $x = num($i1, $f1);
        $y = num($i2, $f2);
        foreach ([0, 3, 25] as $scale) {
            $lines[] = bcadd($x, $y, $scale) . ' ' . bcsub($x, $y, $scale) . ' ' . bcmul($x, $y, $scale);
            $lines[] = bcdiv($x, $y, $scale) . ' ' . bcmod($x, $y, $scale) . ' ' . implode(',', bcdivmod($x, $y, $scale));
            $lines[] = bccomp($x, $y, $scale) . bccomp($x, $x . '1', $scale);
        }
    }
}
echo md5(implode("\n", $lines)), "\n";

// divisors with leading and trailing zeros, ones and powers of ten
foreach (['1', '-1', '1.000', '10', '0.01', '100000000', '0.0000001', '1000000000000000000000', '7', '99999999', '100000001', '123456789123456789'] as $d) {
    foreach (['12.3', '-0.0005', '98765432109876543210.0123456789', '1'] as $n) {
        echo bcdiv($n, $d, 12), ' ', bcmod($n, $d, 5), "\n";
    }
}

foreach (['2', '-3', '0.5', '1.0001', '-12.75', '99999999', '123456789.123'] as $b) {
    foreach ([0, 1, 2, 3, 7, 16, 33, -1, -2, -5] as $e) {
        echo bcpow($b, (string) $e, 10), "\n";
    }
}
echo md5(bcpow('7', '1234')), ' ', md5(bcpow('-1.5', '301', 50)), "\n";

foreach (['0', '1', '2', '0.0004', '0.25', '15241578780673678515622620750190521', '99999999999999999999.999', '0.000000001'] as $n) {
    foreach ([0, 4, 30] as $scale) {
        echo bcsqrt($n, $scale), "\n";
    }
}

foreach ([['4', '13', '497'], ['-7', '3', '10'], ['123456789', '987654321', '1000000007'], ['2', '0', '5'], ['0', '5', '3'], ['5', '1000', '-13']] as [$b, $e, $m]) {
    echo bcpowmod($b, $e, $m), ' ', bcpowmod($b, $e, $m, 3), "\n";
}

$modes = [RoundingMode::HalfAwayFromZero, RoundingMode::HalfTowardsZero, RoundingMode::HalfEven, RoundingMode::HalfOdd, RoundingMode::TowardsZero, RoundingMode::AwayFromZero, RoundingMode::NegativeInfinity, RoundingMode::PositiveInfinity];
foreach (['0', '1.5', '-1.5', '2.5', '-2.5', '1.55', '1.45', '1.4500000001', '-0.0005', '999.999', '-999.5', '12345', '0.00', '5', '-50', '149'] as $n) {
    foreach ([-4, -3, -2, -1, 0, 1, 2, 5] as $p) {
        $row = [];
        foreach ($modes as $m) $row[] = bcround($n, $p, $m);
        echo $n, ' ', $p, ' ', implode(' ', $row), "\n";
    }
}
foreach (['1.5', '-1.5', '0.5', '-0.4', '12.000', '-0', '0.0001'] as $n) {
    echo bcfloor($n), ' ', bcceil($n), "\n";
}
var_dump(bcround('5', PHP_INT_MIN), bcround('5', -3, RoundingMode::AwayFromZero), bcround('-5', -3, RoundingMode::NegativeInfinity));
