<?php
// compile warnings are put back in source order with a stable n log n sort:
// an early-bound class compiles first, so its warnings sat before all of
// the file's others and an insertion sort moved each later one past all of
// them (about 3 seconds for this file on a debug build)
$n = 6000;
$file = sys_get_temp_dir() . '/zphp_warnings_order.php';
$body = "<?php\n" . str_repeat("\$a = \"\\400\";\n", $n) . "class Late {\n";
for ($i = 0; $i < $n; $i++) $body .= "    const C$i = \"\\401\";\n";
$body .= "}\necho Late::C0 === \"\\001\" ? \"ok\\n\" : \"bad\\n\";\n";
file_put_contents($file, $body);
ini_set('display_errors', '1');
ini_set('html_errors', '0');
ini_set('log_errors', '0');
ob_start();
$start = microtime(true);
include $file;
$elapsed = microtime(true) - $start;
$out = ob_get_clean();
ini_set('display_errors', '0');
unlink($file);
echo substr($out, -3);
echo substr_count($out, "Octal escape sequence overflow \\400"), " ", substr_count($out, "Octal escape sequence overflow \\401"), "\n";
preg_match_all('/on line (\d+)/', $out, $m);
$lines = array_map('intval', $m[1]);
echo $lines[0], " ", $lines[$n - 1], " ", $lines[$n], " ", $lines[2 * $n - 1], "\n";
$sorted = $lines;
sort($sorted);
var_dump($sorted === $lines);
echo $elapsed < 2.0 ? "fast\n" : "slow: $elapsed\n";
