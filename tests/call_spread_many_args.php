<?php
// a call with thousands of arguments before a spread records where each
// argument came from (for by-reference parameters) through an index, not a
// scan of every earlier one
$n = 12000;
$file = sys_get_temp_dir() . '/zphp_call_spread_many_args.php';
$body = "<?php\n";
for ($i = 0; $i < $n; $i++) $body .= "\$v$i = $i;\n";
$body .= "function plain(...\$vals) { return array_sum(\$vals); }\n";
$body .= "function bump(&...\$refs) { foreach (\$refs as &\$r) \$r += 1; return count(\$refs); }\n";
$body .= "\$tail = [1, 2];\n";
$body .= "\$start = microtime(true);\n";
$args = [];
for ($i = 0; $i < $n; $i++) $args[] = "\$v$i";
$list = implode(', ', $args);
$body .= "echo plain($list, ...\$tail), \"\\n\";\n";
$body .= "echo plain($list, ...\$tail), \"\\n\";\n";
$body .= "\$elapsed = microtime(true) - \$start;\n";
// by reference, within the 255 arguments zphp binds by reference
$refs = implode(', ', array_slice($args, 0, 200));
$body .= "\$none = [];\n";
$body .= "echo bump($refs, ...\$none), ' ', bump($refs, ...\$none), \"\\n\";\n";
$body .= "echo \$v0, ' ', \$v199, ' ', \$v200, \"\\n\";\n";
$body .= "echo \$elapsed < 1.0 ? \"fast\\n\" : \"slow: \$elapsed\\n\";\n";
file_put_contents($file, $body);
include $file;
unlink($file);

// named arguments after a spread keep their own sources
function named(&$a, &$b, ...$rest) { $a .= 'A'; $b .= 'B'; return count($rest); }
$x = 'x'; $y = 'y';
$pre = [];
echo named(...$pre, b: $y, a: $x), ' ', named($x, ...['q', 'r']), " $x $y\n";
