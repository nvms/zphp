<?php
// an included file shares its includer's variables: one symbol table, so a
// variable is one holder whichever file writes it, writes made elsewhere
// (global, $GLOBALS, natives) are visible at once, and an overwritten object
// is destroyed at the overwrite
class IncProbe {
    function __construct(public string $n) {}
    function __destruct() { echo "destruct {$this->n}\n"; }
}
function bumpGlobal() { global $counter; $counter++; }
function setThroughGlobals() { $GLOBALS['viaGlobals'] = 'written by function'; }
function readMatches() { global $matches; echo "matches seen: ", $matches[1], "\n"; }

$counter = 1;
$list = ['main'];
$dropped = 'gone';
$obj = new IncProbe('first');
$probe = null;
include __DIR__ . '/include/shared_scope.php';
var_dump($list, $copy, isset($dropped), isset($created), $counter, $dynName, $extracted, $direct);
$alias[] = 'alias still bound';
echo count($list), "\n";
$list2 = [1, 2];
include __DIR__ . '/include/shared_scope_nested.php';
echo "calls ", $calls, "\n";

function inFunction() {
    $list = ['fn'];
    $dropped = 1;
    $obj = new IncProbe('fn first');
    $probe = null;
    $counter = 10;
    $matches = null;
    include __DIR__ . '/include/shared_scope.php';
    var_dump($list, $copy, $counter, isset($GLOBALS['created']));
}
inFunction();
echo "end\n";
