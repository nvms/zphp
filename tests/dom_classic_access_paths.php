<?php
// writes through a node list's offsets reach its read_dimension handler
// (with no offset it throws), DOMException's code is the public property
// it redeclares, and C14N's xpath option needs the "query" key itself even
// when it holds null

$doc = new DOMDocument();
$doc->loadXML('<r><a/><b/></r>');
$list = $doc->documentElement->childNodes;
$list[0]->nodeValue = 'first';
echo $doc->saveXML($doc->documentElement), "\n";
try {
    $list[][] = 1;
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}
try {
    $list[]->nodeValue = 'x';
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}
$attrs = $doc->documentElement->attributes;
try {
    $attrs[][] = 1;
} catch (Throwable $e) {
    echo $e::class, ': ', $e->getMessage(), "\n";
}

try {
    $doc->createElement('1bad');
} catch (DOMException $e) {
    var_dump($e->code, $e->getCode());
    var_dump($e);
}
$r = new ReflectionProperty('DOMException', 'code');
var_dump($r->isPublic(), $r->getDeclaringClass()->name);

foreach ([['query' => null], ['other' => '//a'], ['query' => '//a']] as $xpath) {
    try {
        var_dump($doc->C14N(false, false, $xpath));
    } catch (Throwable $e) {
        echo $e::class, ': ', $e->getMessage(), "\n";
    }
}
