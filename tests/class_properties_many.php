<?php
// objects of a class with many declared properties find them by name
// through indexes (the class's declarations and the object's slot layout)
// instead of scanning, so listing, reading, copying, comparing and
// serializing them is linear (each of these was quadratic: about 15 seconds
// here on a debug build)
$n = 3000;
$file = sys_get_temp_dir() . '/zphp_class_properties_many.php';
$body = "<?php\nclass Base {\n    const SEED = 5;\n    private \$p0 = 'base private';\n    protected \$shared = 'base';\n";
for ($i = 0; $i < $n; $i++) $body .= "    public \$b$i = $i;\n";
$body .= "    public function basePrivate() { return \$this->p0; }\n}\n";
$body .= "class Wide extends Base {\n    private \$p0 = 'own private';\n    public \$shared = 'own';\n    public \$late = self::SEED * 2;\n";
for ($i = 1; $i < $n; $i++) $body .= "    public \$p$i = " . ($i * 2) . ";\n";
$body .= "    public int \$typed;\n    public function ownPrivate() { return \$this->p0; }\n}\n";
file_put_contents($file, $body);
include $file;
unlink($file);

$start = microtime(true);
$o = new Wide;
$sum = 0;
foreach ($o as $k => $v) if (is_int($v)) $sum += $v;
$arr = (array) $o;
$vars = get_object_vars($o);
$read = 0;
for ($i = 1; $i < $n; $i++) $read += $o->{"p$i"};
$copy = unserialize(serialize($o));
$equal = $copy == $o;
$json = json_encode($o);
ob_start();
var_dump($o);
$dump = ob_get_clean();
$export = var_export($o, true);
$props = (new ReflectionClass('Wide'))->getProperties();
$elapsed = microtime(true) - $start;

echo $sum, " ", count($arr), " ", count($vars), " ", $read, "\n";
var_dump($equal, $o->late, $o->ownPrivate(), $o->basePrivate(), $copy->ownPrivate(), $copy->basePrivate());
echo strlen($json), " ", md5($json), "\n";
echo strlen($dump), " ", md5($dump), "\n";
echo strlen($export), " ", md5($export), "\n";
echo count($props), " ", $props[0]->getName(), " ", end($props)->getName(), "\n";
echo implode(",", array_slice(array_keys($vars), 0, 6)), "\n";
echo json_encode(array_slice($arr, 0, 4)), "\n";
try { echo $o->typed; } catch (Error $e) { echo $e->getMessage(), "\n"; }
$o->dynamicOne = 1;
echo count(get_object_vars($o)), "\n";
echo $elapsed < 2.0 ? "fast\n" : "slow: $elapsed\n";
