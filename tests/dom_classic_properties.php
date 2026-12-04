<?php
// the classic DOM classes' properties come from php's property handler
// tables: their debug view, writes refused or coerced, isset, ?? and unset

$doc = new DOMDocument;
$doc->loadXML('<root a="1" b="2"><child>text</child><!-- c --><?pi data?></root>');
$root = $doc->documentElement;

var_dump($root);
print_r($root->attributes);
var_dump($root->firstChild->nextSibling);

foreach (['nodeName', 'nodeType', 'tagName', 'childNodes', 'parentNode'] as $prop) {
    try {
        $root->$prop = 'x';
    } catch (Error $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
class Sub extends DOMElement
{
    function poke()
    {
        try {
            $this->nodeName = 'x';
        } catch (Error $e) {
            echo $e->getMessage(), "\n";
        }
    }
}
$doc->registerNodeClass('DOMElement', 'Sub');
$doc->createElement('s')->poke();
$doc->registerNodeClass('DOMElement', null);

try {
    unset($root->nodeValue);
} catch (Error $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
try {
    $root->nodeValue = [];
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
try {
    $doc->formatOutput = [];
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}

$doc->formatOutput = 1;
var_dump($doc->formatOutput);
$root->nodeValue = 42;
var_dump($root->nodeValue, $root->textContent);

var_dump(isset($root->prefix), isset($root->namespaceURI), isset($doc->documentElement->nodeName));
var_dump($root->namespaceURI ?? 'none', $doc->documentElement->tagName ?? 'none');
var_dump(property_exists($root, 'nodeName'), property_exists($root, 'nope'));
var_dump(empty($root->childNodes->length), empty($root->prefix));

$root->custom = 'dynamic';
var_dump($root->custom);

$ref = $doc->createEntityReference('ent');
try {
    $ref->textContent = 'x';
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}

$list = $doc->getElementsByTagName('*');
var_dump(count($list), $list->length, $list[0]->nodeName, $list['1']->nodeName, $list['x'], isset($list[5]));
$list[0]->setAttribute('c', '3');
$attrs = $doc->documentElement->attributes;
var_dump($attrs['a']->value, $attrs[1]->name, isset($attrs['c']), isset($attrs['nope']));
foreach ($attrs as $name => $attr) {
    echo $name, '=', $attr->value, "\n";
}
foreach ($doc->documentElement->childNodes as $i => $node) {
    echo $i, ':', get_class($node), "\n";
}
$it = $list->getIterator();
echo get_class($it), ' ', iterator_count(new IteratorIterator($it)), "\n";
try {
    iterator_count(new IteratorIterator($it));
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    $x = &$list[];
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    $list[0] = 1;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    clone $list;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
var_dump([...$doc->documentElement->childNodes] == iterator_to_array($doc->documentElement->childNodes));
