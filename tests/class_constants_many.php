<?php
// a class with many constants compiles in linear time: the redefinition
// check looks names up in a set instead of comparing each constant with all
// those before it (about 4 seconds for 12000 on a debug build)
$n = 12000;
$file = sys_get_temp_dir() . '/zphp_class_constants_many.php';
$body = "<?php\nclass Many {\n";
for ($i = 0; $i < $n; $i++) $body .= "    const K$i = $i;\n    const k$i = -$i;\n";
$body .= "}\n";
file_put_contents($file, $body);
$start = microtime(true);
include $file;
$elapsed = microtime(true) - $start;
unlink($file);
echo Many::K0, " ", Many::k1, " ", Many::K11999, " ", Many::k11999, "\n";
echo $elapsed < 2.0 ? "fast\n" : "slow: $elapsed\n";

// the redefinition is still found, at the second declaration
file_put_contents($file, "<?php\nclass Dup {\n" . str_repeat("    const A = 1;\n    const B = 2;\n", 1) . "    const a = 3;\n    const B = 4;\n}\n");
register_shutdown_function(fn() => unlink($file));
include $file;
