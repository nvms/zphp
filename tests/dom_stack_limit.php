<?php
// normalize(), normalizeDocument() and isEqualNode() walk the tree
// recursively: a tree deeper than the native stack allows ends in php's
// Error instead of a crash, and shallow trees still work

$child = <<<'PHP'
<?php
function deep(DOMDocument $doc, int $depth): DOMElement {
    // bottom-up keeps each insertion's cycle check cheap
    $node = $doc->createElement('leaf', 'x');
    for ($i = 0; $i < $depth; $i++) {
        $parent = $doc->createElement('a');
        $parent->appendChild($node);
        $node = $parent;
    }
    return $node;
}

$doc = new DOMDocument();
$doc->appendChild(deep($doc, 25000));
foreach (['normalize', 'normalizeDocument'] as $method) {
    try {
        var_dump($doc->$method());
    } catch (Error $e) {
        echo "$method: ", $e::class, ": ", $e->getMessage(), "\n";
        var_dump($e->getPrevious());
    }
}

$doc1 = new DOMDocument();
$doc1->appendChild(deep($doc1, 25000));
try {
    var_dump($doc->documentElement->isEqualNode($doc1->documentElement));
} catch (Error $e) {
    echo "isEqualNode: ", $e::class, ": ", $e->getMessage(), "\n";
}
// a node is equal to itself without a walk
var_dump($doc->documentElement->isEqualNode($doc->documentElement));
PHP;

$file = tempnam(sys_get_temp_dir(), 'dsl');
file_put_contents($file, $child);
$php = escapeshellarg(PHP_BINARY);
echo shell_exec("$php -n -d zend.max_allowed_stack_size=256K " . escapeshellarg($file));
unlink($file);

$a = new DOMDocument();
$a->loadXML('<r><a>x</a><b/></r>');
$a->documentElement->firstChild->appendChild($a->createTextNode(''));
$a->documentElement->firstChild->appendChild($a->createTextNode('y'));
$a->normalize();
echo $a->saveXML();
$b = new DOMDocument();
$b->loadXML('<r><a>xy</a><b/></r>');
var_dump($a->documentElement->isEqualNode($b->documentElement));
