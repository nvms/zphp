<?php
// declare(ticks=N) above 65535 is not clamped: the value goes to
// ZEND_TICKS' 32-bit extended_value as php compiles it
function tf() { $GLOBALS['ticks']++; }
register_tick_function('tf');
$statements = str_repeat("echo '';\n", 1000);
$runs = ['70000' => 160, '65536' => 160, '131071' => 160, '1.5e5' => 160, '0x10001' => 140, '0b10000000000000001' => 140, '4294967297' => 3, '4294967296' => 2];
$k = 0;
foreach ($runs as $n => $calls) {
    $k++;
    eval("declare(ticks=$n);\nfunction f$k() {\n$statements}");
    $ticks = 0;
    for ($i = 0; $i < $calls; $i++) ("f$k")();
    echo "$n: $ticks\n";
}
eval("declare(ticks=-1);");
