<?php
// a read chain longer than 32 links whose keys are computed: php evaluates
// every key before the first fetch (zend_delayed_compile_dim), however long
set_error_handler(function ($no, $msg) { echo "  warning: $msg\n"; return true; });
function k($i) { echo "k$i "; return $i; }
$a = [];
$code = '$r = $a';
for ($i = 0; $i < 40; $i++) $code .= "[k($i)]";
$code .= ';';
eval($code);
echo "\n";
var_dump($r);

// a nested array long enough to be found
$deep = 'end';
for ($i = 299; $i >= 0; $i--) $deep = [$i => $deep];
$code = '$r = $deep';
for ($i = 0; $i < 300; $i++) $code .= ($i % 50 == 0) ? "[k($i)]" : "[$i]";
$code .= ';';
eval($code);
echo "\n", $r, "\n";

// properties and keys mixed, the base an object
$o = new stdClass;
$cur = $o;
for ($i = 0; $i < 36; $i++) { $cur->{"p$i"} = new stdClass; $cur = $cur->{"p$i"}; }
$cur->v = ['x' => 'found'];
$code = '$r = $o';
for ($i = 0; $i < 36; $i++) $code .= "->{'p' . k($i)}";
$code .= "->v['x'];";
eval($code);
echo "\n", $r, "\n";

// a long chain on a function result keeps its order
function base() { echo "base "; return []; }
$code = '$r = base()';
for ($i = 0; $i < 34; $i++) $code .= "[k($i)]";
$code .= ';';
eval($code);
echo "\n";

// a plain chain thousands of links long compiles
$code = '$r = $a';
for ($i = 0; $i < 5000; $i++) $code .= "[$i]";
$code .= ';';
$start = microtime(true);
eval($code);
echo microtime(true) - $start < 1.0 ? "fast\n" : "slow\n";
