<?php
// included from shared_scope.php: two include frames over one scope
$list[] = 'nested';
$nestedVar = 'nested var';
static $calls = 0;
$calls++;
echo "nested static ", $calls, "\n";
unset($created);
