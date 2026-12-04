<?php
// css selectors on the modern dom: querySelector(All), matches, closest

$html = <<<HTML
<!DOCTYPE html>
<html><body>
<div id="main" class="box Big" lang="en-US" data-x="hello world">
  <p class="first">one <b>bold</b></p>
  <p>two</p>
  <!-- comment -->
  <span title="a-b">three</span>
  <ul><li>1</li><li class="odd">2</li><li>3</li><li>4</li><li>5</li></ul>
  <input type="CHECKBOX" checked><input type="text" required placeholder="x" readonly>
  <fieldset disabled><legend><input id="in-legend"></legend><input id="outside"></fieldset>
  <a href="#">link</a><a>no link</a>
  <div contenteditable="true" id="ce"></div><div id="empty"><!-- only a comment --></div>
</div>
</body></html>
HTML;

$doc = Dom\HTMLDocument::createFromString($html, LIBXML_NOERROR);

function show(string $sel, $root) {
    try {
        $list = $root->querySelectorAll($sel);
        $out = [];
        foreach ($list as $n) {
            $id = $n->getAttribute('id');
            $out[] = $n->nodeName . ($id !== null ? "#$id" : '') . '(' . trim(substr($n->textContent, 0, 8)) . ')';
        }
        echo str_pad($sel, 32), ' => ', count($list), ' ', implode(' ', $out), "\n";
    } catch (Throwable $e) {
        echo str_pad($sel, 32), ' => ', get_class($e), ' ', $e->getCode(), ': ', $e->getMessage(), "\n";
    }
}

foreach ([
    'p', 'P', 'div p', 'div > p', 'p + p', 'p ~ span', '.box', '.big', '.Big', '#main', '#MAIN',
    '[data-x]', '[data-x="hello world"]', '[data-x~="world"]', '[title|="a"]', '[data-x^="hel"]',
    '[data-x$="rld"]', '[data-x*="o w"]', '[lang|=en i]', '[type="checkbox"]', '[type="checkbox" s]',
    'li:first-child', 'li:last-child', 'li:nth-child(2n+1)', 'li:nth-last-child(2)', 'li:nth-child(odd of .odd)',
    'li:nth-of-type(3)', 'li:only-child', 'b:only-of-type', 'p:not(.first)', 'div:has(> ul)', ':is(b, span)',
    ':where(ul) li', 'input:checked', 'input:required', 'input:optional', 'input:placeholder-shown',
    'input:read-only', ':read-write', 'input:disabled', 'input:enabled', 'a:link', 'a:any-link', 'div:empty',
    'html:root', 'p::before', 'p:hover', '*', 'ul *', 'p, span', 'span, p', ':blank', '', '!!', 'p >',
    'li:nth-child(n+3):nth-child(-n+4)', 'div#main.box > p.first b',
] as $sel) {
    show($sel, $doc);
}

$b = $doc->querySelector('b');
var_dump($b->matches('p > b'), $b->matches('div > b'), $b->closest('div')?->getAttribute('id'), $b->closest('ul'));
var_dump($doc->querySelector('nothing-here'));
try {
    $b->matches('{');
} catch (DOMException $e) {
    echo $e->getMessage(), "\n";
}
try {
    $b->closest('a ::: b');
} catch (DOMException $e) {
    echo $e->getMessage(), "\n";
}

// xml documents compare names case-sensitively and match namespaced elements
$xml = Dom\XMLDocument::createFromString('<root xmlns:x="urn:x"><Item a="1"/><item A="2"/><x:item/></root>');
show('item', $xml);
show('Item', $xml);
show('[a]', $xml);
show('[A]', $xml);
show(':root', $xml);
show('root > *', $xml->documentElement);

// quirks mode makes class and id matching case-insensitive
$quirks = Dom\HTMLDocument::createFromString('<p class="Foo" id="Bar">q</p>', LIBXML_NOERROR);
show('.foo', $quirks);
show('#bar', $quirks);
