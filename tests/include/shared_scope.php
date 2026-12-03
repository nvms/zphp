<?php
// included by tests/include_shared_scope.php: runs in the includer's scope
$list[] = 'from include';
$copy = $list;
$copy[] = 'copy only';
$alias = &$list;
$alias[] = 'through alias';
$created = 'made in include';
unset($dropped);
$probe = new IncProbe('second');
echo "include sees count ", count($list), "\n";
$obj = 'replaced';
echo "after overwrite\n";
${'dyn' . 'Name'} = 'dynamic';
extract(['extracted' => 'yes']);
$names = array_keys(get_defined_vars());
sort($names);
echo implode(',', array_filter($names, fn($n) => in_array($n, ['list', 'copy', 'created', 'dynName', 'extracted', 'obj']))), "\n";
echo implode(',', array_keys(compact('created', 'extracted'))), "\n";
bumpGlobal();
echo "global write seen: ", $counter, "\n";
setThroughGlobals();
echo "\$GLOBALS write seen: ", $viaGlobals, "\n";
$GLOBALS['direct'] = 'set via $GLOBALS here';
echo $direct, "\n";
preg_match('/(b+)/', 'abbbc', $matches);
readMatches();
include __DIR__ . '/shared_scope_nested.php';
echo "nested left ", count($list), " ", $nestedVar, "\n";
