<?php
// scopes holding thousands of variables: an include or eval sharing them,
// a function's frame going away and the globals destroyed at shutdown look
// each variable's slot up by name instead of scanning every slot
$n = 15000;
$file = sys_get_temp_dir() . '/zphp_scope_variables_many.php';
$body = "<?php\n";
for ($i = 0; $i < $n; $i++) $body .= "\$v$i = $i;\n";
$body .= "\$obj_a = new Noisy('a'); \$obj_b = new Noisy('b');\n";
file_put_contents($file, $body);

class Noisy {
    function __construct(public string $name) {}
    function __destruct() { echo "destruct {$this->name}\n"; }
}

$start = microtime(true);
// into the global scope
include $file;
echo $v0 + $v14999, "\n";

// into a function's scope, which then returns
function scoped($file) {
    $local = 'kept';
    include $file;
    $code = '';
    for ($i = 0; $i < 3000; $i++) $code .= "\$w$i = \$v$i + 1;";
    eval($code);
    return $w2999 + $v14999 . " $local";
}
echo scoped($file), "\n";

// eval in the global scope sees and adds variables
$code = '';
for ($i = 0; $i < 3000; $i++) $code .= "\$e$i = \$v" . ($i * 5) . ';';
eval($code);
echo $e2999, "\n";
unlink($file);
$elapsed = microtime(true) - $start;
echo $elapsed < 1.0 ? "fast\n" : "slow: $elapsed\n";
$late = new Noisy('late');
echo "end\n";
