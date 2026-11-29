<?php
// an undefined key read from a temporary array runs the error handler while
// the array is still held: it is freed only once the read is done
set_error_handler(function ($no, $msg) {
    echo "  warning: $msg\n";
    // the handler allocates and frees, which drains pending releases
    $junk = [];
    for ($i = 0; $i < 50; $i++) $junk[] = [$i, str_repeat('x', $i)];
    unset($junk);
    return true;
});
class Noisy { function __destruct() { echo "  destruct\n"; } }
function base() { echo "base "; return ['a' => 1, 'obj' => new Noisy]; }
function k($i) { echo "k$i "; return $i; }
$r = base()[k(0)];
var_dump($r);
$r = base()[k(0)][k(1)];
var_dump($r);
$r = base()['missing'];
var_dump($r);
$r = base()['a'];
var_dump($r);
echo strlen(base()['nope'] ?? 'dflt'), "\n";
function nested() { return [[1, 2], ['x' => new Noisy]]; }
var_dump(nested()[1]['y']);
var_dump(nested()[0][5]);
echo "done\n";
