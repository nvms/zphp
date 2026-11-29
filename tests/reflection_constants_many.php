<?php
// ReflectionClass::getConstants() over a class with many constants runs in
// linear time: names already listed are kept in a set instead of being
// compared with each new one (about 3.5 seconds for 12000 on a debug build)
interface HasLimit { const LIMIT = 10; const SHARED = 'iface'; }
class Base { const SHARED = 'base'; private const HIDDEN = 1; protected const P = 2; }
$n = 12000;
$file = sys_get_temp_dir() . '/zphp_reflection_constants_many.php';
$body = "<?php\nclass Wide extends Base implements HasLimit {\n";
for ($i = 0; $i < $n; $i++) $body .= "    const K$i = $i;\n";
$body .= "    const SHARED = 'own';\n}\n";
file_put_contents($file, $body);
include $file;
unlink($file);
$start = microtime(true);
$all = (new ReflectionClass('Wide'))->getConstants();
$refs = (new ReflectionClass('Wide'))->getReflectionConstants();
$elapsed = microtime(true) - $start;
echo count($all), " ", count($refs), "\n";
var_dump(array_slice($all, 0, 2), array_slice($all, -4));
echo $refs[$n]->getName(), " ", $refs[$n]->getDeclaringClass()->getName(), "\n";
echo $elapsed < 1.5 ? "fast\n" : "slow: $elapsed\n";
