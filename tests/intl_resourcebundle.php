<?php
// ResourceBundle and the resourcebundle_* functions, ported from php's
// resourcebundle/; the bundle is php-src's test bundle (root and es)

$dir = __DIR__ . '/fixtures/intl_resourcebundle';
function show($v) {
    echo is_object($v) ? get_class($v) . ' of ' . count($v) : var_export($v, true), ' | ', intl_get_error_code(), ' ', intl_get_error_message(), "\n";
}

$r = new ResourceBundle('es', $dir);
show(count($r));
show($r['teststring']);
show($r->get('testint'));
show($r['testvector']);
show(bin2hex($r['testbin']));
show($r['testtable']);
show($r['testtable']['minor']);
show($r[5][2]);
show($r['nope']);
show($r->get(99));
var_dump($r->getErrorCode(), $r->getErrorMessage());
show(resourcebundle_get($r, 'teststring'));
show(resourcebundle_count($r));
show(resourcebundle_get_error_code($r));

// without fallback: es_MX falls back to es
$f = ResourceBundle::create('es_MX', $dir, false);
show($f);
$f = ResourceBundle::create('es_MX', $dir);
show($f->get('teststring', false));
show($f->get('teststring'));
show(resourcebundle_create('xx', $dir . '/missing'));
show(resourcebundle_create('es', $dir . '/missing', false));

foreach ($r as $k => $v) {
    echo $k, ' => ', is_object($v) ? 'bundle(' . count($v) . ')' : (is_array($v) ? implode(',', $v) : bin2hex($v)), "\n";
}
foreach ($r['testarray'] as $k => $v) {
    echo $k, ' => ', $v, "\n";
}
var_dump(iterator_to_array($r->get('testtable')));
$it = $r->getIterator();
var_dump(get_class($it), $it->key(), $it->current());
$it->next();
$it->next();
var_dump($it->key(), $it->valid());
$it->rewind();
var_dump($it->key());

var_dump($r instanceof Traversable, $r instanceof Countable, $r instanceof IteratorAggregate);
var_dump(array_slice(resourcebundle_locales($dir), 0, 5));

foreach ([fn() => $r[1.5], fn() => $r[[]], fn() => $r[''], fn() => $r->get(''), fn() => resourcebundle_get($r, 1 << 40), fn() => $r[1 << 40], fn() => isset($r['teststring']), fn() => empty($r['teststring']), fn() => $r->get([]), fn() => $r->__construct('es', $dir), fn() => new ResourceBundle('es', str_repeat('x', 5000)), fn() => clone $r] as $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
var_dump($r['nope'] ?? 'default');
try {
    $ref = &$r[];
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    new ResourceBundle('es', $dir . '/missing');
} catch (IntlException $e) {
    echo $e->getMessage(), "\n";
}
try {
    new ResourceBundle(str_repeat('x', 200), $dir);
} catch (IntlException $e) {
    echo $e->getMessage(), "\n";
}

function inner($r) {
    $r['missing'];
    echo intl_get_error_message(), "\n";
}
inner($r);

class MyBundle extends ResourceBundle {
    public function __construct() {}
}
$m = new MyBundle();
try {
    $m->count();
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
var_dump($m['x']);
echo intl_get_error_message(), "\n";
