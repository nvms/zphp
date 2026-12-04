<?php
// classic dom edges: a load path too long to expand fails quietly, a
// closure registered under an integer key has no name to use, subclasses
// that implement __sleep/__wakeup serialize while the dom classes refuse,
// and an attribute list from simplexml imports as its attribute node

$dom = new DOMDocument();
var_dump($dom->load(str_repeat(" ", PHP_MAXPATHLEN + 1)));
var_dump(@$dom->schemaValidate(str_repeat(" ", PHP_MAXPATHLEN + 1)));

$xpath = new DOMXPath($dom);
foreach ([[function () {}], [var_dump(...)], ['strtoupper', 'x' => 'strtolower']] as $restrict) {
    try {
        $xpath->registerPhpFunctions($restrict);
        echo "registered\n";
    } catch (Throwable $e) {
        echo $e::class, ': ', $e->getMessage(), "\n";
    }
}

class SleepyDocument extends DOMDocument
{
    private $xmlData;

    public function __sleep(): array
    {
        $this->xmlData = $this->saveXML();
        return ['xmlData'];
    }

    public function __wakeup(): void
    {
        $this->loadXML($this->xmlData);
    }
}

$doc = new SleepyDocument();
$doc->loadXML('<tag>value</tag>');
$s = serialize($doc);
echo $s, "\n";
echo unserialize($s)->saveXML();

foreach ([new DOMDocument(), new DOMElement('e'), new DOMText('t')] as $node) {
    try {
        serialize($node);
    } catch (Throwable $e) {
        echo $e::class, ': ', $e->getMessage(), "\n";
    }
}
foreach (['DOMDocument', 'DOMElement'] as $class) {
    try {
        unserialize(sprintf('O:%d:"%s":0:{}', strlen($class), $class));
    } catch (Throwable $e) {
        echo $e::class, ': ', $e->getMessage(), "\n";
    }
}

$root = simplexml_load_string('<root xmlns:x="urn:x" x:attr="foo" plain="bar"/>');
$attr = dom_import_simplexml($root->attributes('urn:x'));
var_dump($attr::class, $attr->nodeName, $attr->textContent);
$attr = dom_import_simplexml($root->attributes());
var_dump($attr::class, $attr->nodeName, $attr->textContent);
$attr = dom_import_simplexml($root['plain']);
var_dump($attr::class, $attr->nodeName, $attr->textContent);
