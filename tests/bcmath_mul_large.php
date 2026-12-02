<?php
// bcmul multiplies eight decimal digits at a time, as libbcmath's
// bc_standard_mul does: products of every size, sign and scale match php,
// including the carries of long runs of nines
mt_srand(7);
function digits(int $n): string
{
    $s = (string) mt_rand(1, 9);
    for ($i = 1; $i < $n; $i++) $s .= mt_rand(0, 9);
    return $s;
}
$hash = '';
foreach ([1, 2, 7, 8, 9, 15, 16, 17, 31, 64, 100, 257, 1000] as $la) {
    foreach ([1, 8, 9, 33, 500] as $lb) {
        foreach ([0, 3] as $scale) {
            $a = digits($la);
            $b = digits($lb);
            $x = (mt_rand(0, 1) ? '-' : '') . substr($a, 0, max(1, $la - 2)) . '.' . substr($a, -2);
            $neg = $x[0] === '-' ? substr($x, 1) : '-' . $x;
            $hash .= bcmul($a, $b) . bcmul($x, $b, $scale) . bcmul($b, $neg, $scale + 5);
        }
    }
}
echo md5($hash), "\n";
foreach ([1, 2, 8, 9, 64, 1000, 4096] as $n) {
    $nines = str_repeat('9', $n);
    echo $n, ' ', md5(bcmul($nines, $nines)), "\n";
}
var_dump(bcmul('0', str_repeat('9', 100)), bcmul('-0.000', '5', 2), bcmul('12345678', '87654321'), bcmul('99999999.99999999', '99999999.99999999', 16));
$big = str_repeat('99999999', 2048);
echo bcmul($big, $big) === str_repeat('9', 16383) . '8' . str_repeat('0', 16383) . '1' ? "ok\n" : "wrong\n";
