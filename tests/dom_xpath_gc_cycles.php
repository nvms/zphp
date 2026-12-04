<?php
// what a DOMXPath's callbacks hold is part of the cycle collector's graph:
// a node handed to a callback that points back at the xpath, and a
// registered closure that captures it, are collected with it

$doc = new DOMDocument();
$doc->loadXML('<r><a/></r>');

function cb($n)
{
    @$n[0]->back = $GLOBALS['the_xp'];
    return true;
}

$xp = new DOMXPath($doc);
$xp->registerNamespace('php', 'http://php.net/xpath');
$xp->registerPhpFunctions();
$GLOBALS['the_xp'] = $xp;
$wr = WeakReference::create($xp);
var_dump($xp->query('/r/a[php:function("cb", .)]')->length);
unset($xp, $GLOBALS['the_xp']);
var_dump($wr->get() === null);
gc_collect_cycles();
var_dump($wr->get() === null);

$xp = new DOMXPath($doc);
$xp->registerNamespace('php', 'http://php.net/xpath');
$xp->registerPhpFunctions(['keep' => function ($nodes) use ($xp) {
    return $xp->document === $nodes[0]->ownerDocument;
}]);
$wr = WeakReference::create($xp);
var_dump($xp->evaluate('boolean(php:function("keep", /r))'));
unset($xp);
var_dump($wr->get() === null);
gc_collect_cycles();
var_dump($wr->get() === null);

// with no cycle the xpath stays while it is used
$xp = new DOMXPath($doc);
$xp->registerNamespace('php', 'http://php.net/xpath');
$xp->registerPhpFunctions('strtoupper');
gc_collect_cycles();
var_dump($xp->evaluate('php:function("strtoupper", "ok")'));
echo $doc->saveXML($doc->documentElement), "\n";
