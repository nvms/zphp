<?php
// by-reference arguments past the 256th bind to their variables
function tail(&...$rs) { foreach ($rs as $i => &$v) $v = "w$i"; }
function pick($a, &$b, &...$rest) { $b = 'b'; $rest[array_key_last($rest)] = 'last'; }
function run() {
    $vars = array_fill(0, 300, 'v');
    eval('tail(' . implode(', ', array_map(fn($i) => "\$vars[$i]", range(0, 299))) . ');');
    echo $vars[0], ' ', $vars[255], ' ', $vars[256], ' ', $vars[299], "\n";
    $x = 'x';
    $more = array_fill(0, 290, 'm');
    eval('pick(1, $x, ' . implode(', ', array_map(fn($i) => "\$more[$i]", range(0, 289))) . ');');
    echo $x, ' ', $more[288], ' ', $more[289], "\n";
    $list = array_fill(0, 270, 0);
    eval('tail(' . implode(', ', array_map(fn($i) => "\$list[$i]", range(0, 269))) . ');');
    echo count(array_filter($list, fn($v) => str_starts_with($v, 'w'))), "\n";
}
run();
