<?php
// writes to an array variable inside included and eval'd code modify it in
// place: the includer's variable and the included code's are one holder, so
// nothing copies the array per write (this ran in quadratic time when they
// were counted as two)
$big = array_fill(0, 200000, 1);
include __DIR__ . '/include/array_writes_scale.php';
echo count($big), "\n";

function viaFunction() {
    $big = array_fill(0, 200000, 1);
    include __DIR__ . '/include/array_writes_scale.php';
    eval('for ($i = 0; $i < 200000; $i++) $big[$i] = 3;');
    echo array_sum($big), "\n";
}
viaFunction();

function bump(&$x) { $x++; }
function byRefInEval() {
    $list = array_fill(0, 20000, 0);
    eval('for ($i = 0; $i < 20000; $i++) bump($list[$i]);');
    echo array_sum($list), "\n";
}
byRefInEval();

$closure = function () {
    $acc = [];
    eval('for ($i = 0; $i < 100000; $i++) $acc[] = $i;');
    return count($acc);
};
echo $closure(), "\n";
