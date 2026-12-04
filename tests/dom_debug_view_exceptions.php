<?php
// a dom object whose property handlers throw (no node, a DOMXPath subclass
// that skipped the parent constructor) is still dumped in full: the
// exception is thrown once var_dump or print_r has printed, chaining the
// ones later properties threw, and listings that don't use the debug view
// don't throw

class Demo extends DOMXPath
{
    public function __construct() {}
}

$demo = new Demo;
try {
    var_dump($demo);
    echo "not thrown\n";
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
    var_dump($e->getPrevious());
}
try {
    print_r($demo);
    echo "\nnot thrown\n";
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}
try {
    $s = print_r($demo, true);
    echo "not thrown\n";
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
    var_dump(isset($s));
}
var_export($demo);
echo "\n";
var_dump((array) $demo, get_object_vars($demo));
try {
    var_dump($demo->document);
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}

$rc = new ReflectionClass('DOMNode');
$node = $rc->newInstanceWithoutConstructor();
try {
    var_dump($node);
} catch (Throwable $e) {
    $depth = 0;
    for ($p = $e; $p; $p = $p->getPrevious()) $depth++;
    echo $e::class, ': ', $e->getMessage(), ' (', $depth > 1 ? 'chained' : 'single', ")\n";
}
try {
    var_dump([$node, 'after the node', $demo]);
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}
try {
    $node->removeChild($node);
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}
