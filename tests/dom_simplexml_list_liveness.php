<?php
// a dom node list sees changes simplexml makes to the same document:
// unsetting a numbered element, writing a child, adding a child

$doc = new DOMDocument;
$doc->loadXML('<root><e i="1"/><e i="2"/><e i="3"/><e i="4"/></root>');
$list = $doc->getElementsByTagName('e');
echo $list->length, ' ', $list->item(1)->getAttribute('i'), "\n";
$s = simplexml_import_dom($doc->documentElement);

unset($s->e[1]);
echo $list->length, ' ', $list->item(1)->getAttribute('i'), "\n";
unset($s->e[7]);
echo $list->length, "\n";

$s->addChild('e', 'added');
echo $list->length, ' ', $list->item($list->length - 1)->textContent, "\n";

$s->f = 'text';
$f = $doc->getElementsByTagName('f');
echo $f->length, "\n";
$s->f = 'other';
echo $f->item(0)->textContent, "\n";

$kept = $s->e[0];
unset($s->e[0]);
echo $list->length, ' ', $kept->getName(), "\n";
echo $doc->saveXML($doc->documentElement), "\n";
