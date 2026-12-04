<?php
// XMLReader as php_xmlreader.c has it: virtual properties, the static and
// instance openers, streams, attributes, parser properties, relaxng and
// expand() into the dom

$xml = '<?xml version="1.0"?><root xmlns:p="urn:p" a="1" p:b="2"><item id="x">one</item><!-- c --><empty/><p:n>two</p:n></root>';

$r = new XMLReader();
var_dump($r->nodeType, $r->name, isset($r->name), isset($r->nope));
try {
    $r->read();
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    $r->getParserProperty(XMLReader::VALIDATE);
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
var_dump($r->XML($xml));
$r->read();
var_dump($r->name, $r->nodeType === XMLReader::ELEMENT, $r->attributeCount, $r->hasAttributes, $r->depth);
var_dump($r->getAttribute('a'), $r->getAttributeNs('b', 'urn:p'), $r->getAttributeNo(1), $r->getAttribute('zz'));
var_dump($r->lookupNamespace('p'), $r->moveToAttribute('a'), $r->name, $r->value, $r->moveToNextAttribute(), $r->localName, $r->prefix, $r->namespaceURI);
var_dump($r->moveToElement(), $r->moveToAttributeNo(5));
try {
    $r->getAttribute('');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    $r->moveToAttributeNs('b', '');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    $r->name = 'x';
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    unset($r->depth);
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
$r->read();
var_dump($r->readOuterXml(), $r->readInnerXml(), $r->readString(), $r->isEmptyElement);
var_dump($r->next('n'), $r->name, $r->readString(), $r->next(), $r->read());
var_dump($r->close());

echo "-- static and instance open\n";
$s = XMLReader::XML('<a><b/></a>');
var_dump(get_class($s), $s->read(), $s->name);
var_dump(@XMLReader::open('no/such/file.xml'));
$t = new XMLReader();
var_dump($t->open('data:text/xml,<x><y/></x>'), $t->read(), $t->name);
try {
    XMLReader::fromString('');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    XMLReader::fromString('<a/>', 'no-such-encoding');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

echo "-- streams and custom classes\n";
class MyReader extends XMLReader
{
    public int $field = 7;
    public function __construct()
    {
        echo "constructed\n";
    }
}
$h = fopen('php://memory', 'w+');
fwrite($h, '<doc><v>streamed</v></doc>');
rewind($h);
$m = MyReader::fromStream($h, null, 0, 'urn:base');
var_dump(get_class($m), $m->baseURI);
while ($m->read()) {
    if ($m->nodeType === XMLReader::TEXT) var_dump($m->value);
}
var_dump($m);
$f = MyReader::fromString('<q>1</q>');
var_dump($f->read(), $f->name, $f->field);
fclose($h);
try {
    XMLReader::fromStream($h);
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}

echo "-- parser properties and validation\n";
$v = XMLReader::XML('<root><a>1</a></root>');
var_dump($v->setParserProperty(XMLReader::SUBST_ENTITIES, true), $v->getParserProperty(XMLReader::SUBST_ENTITIES));
try {
    $v->setParserProperty(99, true);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
$rng = '<element name="root" xmlns="http://relaxng.org/ns/structure/1.0"><oneOrMore><element name="a"><text/></element></oneOrMore></element>';
var_dump($v->setRelaxNGSchemaSource($rng));
while ($v->read());
var_dump($v->isValid());
var_dump($v->setRelaxNGSchemaSource(null));
try {
    (new XMLReader())->setRelaxNGSchemaSource($rng);
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}

echo "-- expand\n";
$e = XMLReader::XML('<root><item k="v">text<b/></item></root>');
$e->read();
$e->read();
$node = $e->expand();
var_dump(get_class($node), $node->nodeName, $node->getAttribute('k'), $node->ownerDocument);
$doc = new DOMDocument();
$copy = $e->expand($doc);
$doc->appendChild($copy);
echo $doc->saveXML();
try {
    (new XMLReader())->expand();
} catch (Error $e2) {
    echo $e2->getMessage(), "\n";
}
try {
    clone $e;
} catch (Error $e3) {
    echo $e3->getMessage(), "\n";
}
