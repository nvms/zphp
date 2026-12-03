<?php
// eval'd code shares the scope it runs in, in functions, closures and
// methods: a variable is one holder, so writes separate only from real copies
// and refcounts read as php's
class EvalProbe {
    function __construct(public string $n) {}
    function __destruct() { echo "destruct {$this->n}\n"; }
}
function setRef(&$x, $v) { $x = $v; }

function inFunction() {
    $a = [1, 2];
    $s = str_repeat('s', 3);
    eval('$a[] = 3; debug_zval_dump($a); $b = $a; $b[] = 4; debug_zval_dump($a, $b);');
    eval('$o = new EvalProbe("one"); $o = new EvalProbe("two"); echo "overwritten\n";');
    eval('for ($i = 0; $i < 3; $i++) setRef($a[$i], $i * 10); debug_zval_dump($a);');
    eval('$r = &$a; $r[] = "via ref"; unset($s);');
    var_dump($a, $b, isset($s));
    eval('static $n = 0; $n++; global $g; $g = "global from eval";');
    echo $GLOBALS['g'], "\n";
    eval('eval(\'$a[] = "inner"; $deep = 1;\'); $a[] = "outer";');
    echo implode(',', $a), ' ', $deep, "\n";
}
inFunction();

$closure = function () {
    $items = ['x'];
    eval('$items[] = "y"; $extra = count($items);');
    return [$items, $extra];
};
var_dump($closure());

class Holder {
    private array $data = [];
    function run() {
        $local = [];
        eval('$local["k"] = 1; $this->data[] = $local; $copy = $local; $copy["k"] = 2;');
        var_dump($local, $copy, $this->data);
    }
}
(new Holder)->run();

$top = [1];
eval('$top[] = 2; $GLOBALS["top"][] = 3; $top[] = 4;');
var_dump($top);
$vv = 'named';
eval('$$vv = [5]; ${$vv}[] = 6;');
var_dump($named);
echo "end\n";
