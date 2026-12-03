<?php
// included by tests/include_array_writes_scale.php
for ($i = 0; $i < 200000; $i++) $big[$i] = 2;
$sum = 0;
foreach ($big as $v) $sum += $v;
echo "include sum $sum\n";
