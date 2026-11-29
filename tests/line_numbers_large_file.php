<?php
// line numbers in a large file come from a line index: a warning, an
// exception and a compile-time deprecation near the end of a 50000-line
// file report their lines without counting the newlines before them each
// time (counting made compiling and every lookup linear in the file)

$n = 50000;
$file = sys_get_temp_dir() . '/zphp_line_numbers_' . getmypid() . '.php';
$body = "<?php\n";
for ($i = 0; $i < $n; $i++) $body .= "\$x = $i;\n";
$body .= <<<'PHP'
function warn_many() {
    $sum = 0;
    for ($i = 0; $i < 3000; $i++) $sum += @$GLOBALS['nope'][$i];
    return $sum;
}
echo warn_many(), "\n";
echo $undefined_here ?? "fallback", "\n";
echo $undefined_var;
$e = new Exception("x");
echo "exception line ", $e->getLine(), "\n";
echo "trace line ", (function () { return debug_backtrace()[0]['line']; })(), "\n";
echo "magic line ", __LINE__, "\n";
PHP;
file_put_contents($file, $body);
$errors = [];
set_error_handler(function ($no, $msg, $f, $line) use (&$errors) {
    $key = "$msg on line $line";
    $errors[$key] = ($errors[$key] ?? 0) + 1;
    return true;
});
$start = microtime(true);
include $file;
$elapsed = microtime(true) - $start;
unlink($file);
foreach ($errors as $key => $count) echo "$count x $key\n";
echo $elapsed < 2.5 ? "fast\n" : "slow: $elapsed\n";
