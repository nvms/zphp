<?php
// details of the modern dom that follow the living standard

// serializing a node that isn't in any tree
$doc = Dom\HTMLDocument::createEmpty();
$comment = $doc->createComment('foo');
echo $doc->saveHtml($comment), "\n";
$el = $doc->createElement('p');
$el->append('text', $doc->createElement('b'));
echo $doc->saveHtml($el), "\n";

// html elements in html documents match getElementsByTagName lowercased
$doc = Dom\HTMLDocument::createFromString('<!DOCTYPE html><div>1</div><DIV>2</DIV>', LIBXML_NOERROR);
$doc->body->append($doc->createElementNS('urn:x', 'DIV'), $doc->createElementNS('urn:x', 'div'));
$doc->body->lastChild->textContent = 'x';
foreach (['div', 'DIV', 'Div'] as $name) {
    $list = $doc->getElementsByTagName($name);
    echo $name, ': ', count($list), ' ', implode(',', array_map(fn ($n) => $n->textContent, iterator_to_array($list))), "\n";
}

// only xml versions 1.0 and 1.1 are accepted
$xml = Dom\XMLDocument::createFromString('<root/>');
foreach (['1.1', '0.1', '', '1.0'] as $version) {
    try {
        $xml->xmlVersion = $version;
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
    var_dump($xml->xmlVersion);
}

// a document without a url is about:blank
$created = Dom\XMLDocument::createEmpty();
var_dump($created->documentURI, $created->URL);
$classic = new DOMDocument();
var_dump($classic->documentURI);

// TokenList's variadic tokens have no parameter name in errors
$list = $xml->documentElement->classList;
try {
    $list->add('a', 1);
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
try {
    $list->remove([]);
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}

// negative offsets and counts wrap modulo 2^32 in the modern dom
$doc = Dom\HTMLDocument::createEmpty();
$comment = $doc->createComment('foobarbaz');
var_dump($comment->substringData(2, -(2 ** 32 - 2)));
$comment->insertData(-(2 ** 32 - 1), 'A');
$comment->replaceData(5, -(2 ** 32 - 1), 'B');
echo $doc->saveHtml($comment), "\n";
$classic = (new DOMDocument())->createComment('foobarbaz');
try {
    $classic->substringData(2, -(2 ** 32 - 2));
} catch (DOMException $e) {
    echo $e->getMessage(), "\n";
}

// named arguments and the Dom\DOMException alias
echo Dom\XMLDocument::createFromString('<?xml version="1.0"?><root/>')->saveXml(options: LIBXML_NOXMLDECL), "\n";
try {
    Dom\XMLDocument::createEmpty(encoding: 'foo');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    $doc->createElement('');
} catch (Dom\DOMException $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}

// innerHTML of an xml element must serialize well-formed
$xml = Dom\XMLDocument::createFromString('<root><x/></root>');
$xml->documentElement->firstChild->setAttributeNS('http://www.w3.org/2000/xmlns/', 'xmlns:a', '');
try {
    var_dump($xml->documentElement->innerHTML);
} catch (DOMException $e) {
    echo $e->getMessage(), "\n";
}

// a utf-8 sequence cut off at the parser's 4096 byte chunk boundary
foreach ([str_repeat('A', 4095) . "\xf0\x90" . str_repeat('B', 10), str_repeat('A', 4095) . "\xf0\x90"] as $str) {
    $doc = Dom\HTMLDocument::createFromString($str, LIBXML_NOERROR);
    var_dump(strlen($doc->body->textContent), bin2hex(substr($doc->body->textContent, 4095, 4)));
}

// validators see the declarations the modern dom keeps as attributes
$xsd = '<schema xmlns="http://www.w3.org/2001/XMLSchema" targetNamespace="urn:test" elementFormDefault="qualified">'
    . '<element name="root"><complexType><sequence><element name="item"><complexType>'
    . '<attribute name="target" type="QName"/></complexType></element></sequence></complexType></element></schema>';
$valid = Dom\XMLDocument::createFromString('<root xmlns="urn:test" xmlns:ref="urn:other"><item target="ref:x"/></root>');
var_dump($valid->schemaValidateSource($xsd));
echo $valid->saveXml(), "\n";

try {
    (new DOMDocument())->registerNodeClass('Dom\HTMLDocument', 'DOMDocument');
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
