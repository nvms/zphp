<?php
// passing array elements by reference costs the same however many were
// passed before: each one binds without scanning the earlier bindings
function bump(&$x) { $x++; }
function run($n) {
    $v = array_fill(0, $n, 0);
    for ($i = 0; $i < $n; $i++) bump($v[$i]);
    echo array_sum($v), "\n";
    unset($v);
    $o = new stdClass;
    $o->list = array_fill(0, $n, 1);
    for ($i = 0; $i < $n; $i++) bump($o->list[$i]);
    echo array_sum($o->list), "\n";
}
run(100000);
