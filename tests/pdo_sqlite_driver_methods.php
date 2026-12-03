<?php
// php's pdo_sqlite: user functions, aggregates with a by-reference
// accumulator, collations, the authorizer, blobs, the statement attributes
// and the PDO::sqlite* driver methods

function attempt(callable $f): void
{
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}

$db = new Pdo\Sqlite('sqlite::memory:');
$db->exec('CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, data BLOB)');
$db->exec("INSERT INTO t VALUES (1, 'b', 'hello'), (2, 'a', 'world'), (3, 'C', 'blob!')");

var_dump($db->createFunction('twice', fn($x) => $x * 2, 1, Pdo\Sqlite::DETERMINISTIC));
var_dump($db->query('SELECT twice(id) FROM t')->fetchAll(PDO::FETCH_COLUMN));
var_dump($db->createFunction('boom', function () { throw new RuntimeException('from udf'); }));
attempt(fn() => $db->query('SELECT boom()'));

var_dump($db->createAggregate('joined', function (&$ctx, $row, $value) {
    $ctx .= ($ctx === null ? '' : ',') . $value;
    return $ctx;
}, fn($ctx, $rows) => "$rows:$ctx"));
var_dump($db->query('SELECT joined(name) FROM t')->fetchColumn());
var_dump($db->query('SELECT joined(name) FROM t WHERE id > 9')->fetchColumn());

var_dump($db->createCollation('nocase_rev', fn($a, $b) => strcasecmp($b, $a)));
var_dump($db->query('SELECT name FROM t ORDER BY name COLLATE nocase_rev')->fetchAll(PDO::FETCH_COLUMN));
$db->createCollation('bad', fn($a, $b) => 'x');
attempt(fn() => $db->query('SELECT name FROM t ORDER BY name COLLATE bad')->fetchAll());

$db->setAuthorizer(function (int $action, ?string $a, ?string $b, ?string $c, ?string $d) {
    return $b === 'data' ? Pdo\Sqlite::DENY : Pdo\Sqlite::OK;
});
attempt(fn() => $db->query('SELECT data FROM t'));
var_dump($db->query('SELECT name FROM t WHERE id = 1')->fetchColumn());
$db->setAuthorizer(fn() => 'nope');
attempt(fn() => $db->query('SELECT 1'));
$db->setAuthorizer(null);

$blob = $db->openBlob('t', 'data', 1);
var_dump($blob, stream_get_contents($blob), fwrite($blob, 'x'), fclose($blob));
$blob = $db->openBlob('t', 'data', 2, 'main', Pdo\Sqlite::OPEN_READWRITE);
var_dump(fwrite($blob, 'W'), fseek($blob, 0), stream_get_contents($blob), fwrite($blob, 'too long'), fseek($blob, -100, SEEK_END), fclose($blob));
var_dump($db->query('SELECT data FROM t WHERE id = 2')->fetchColumn());
var_dump($db->openBlob('t', 'data', 99));

$s = $db->prepare('SELECT * FROM t');
var_dump($s->getAttribute(Pdo\Sqlite::ATTR_READONLY_STATEMENT), $s->getAttribute(Pdo\Sqlite::ATTR_BUSY_STATEMENT));
$s->execute();
var_dump($s->getAttribute(Pdo\Sqlite::ATTR_BUSY_STATEMENT));
attempt(fn() => $s->getAttribute(PDO::ATTR_CURSOR));
attempt(fn() => $s->setAttribute(Pdo\Sqlite::ATTR_EXPLAIN_STATEMENT, 5));
var_dump($db->prepare('DELETE FROM t')->getAttribute(Pdo\Sqlite::ATTR_READONLY_STATEMENT));

var_dump($db->getAttribute(Pdo\Sqlite::ATTR_TRANSACTION_MODE));
var_dump($db->setAttribute(Pdo\Sqlite::ATTR_TRANSACTION_MODE, Pdo\Sqlite::TRANSACTION_MODE_IMMEDIATE), $db->getAttribute(Pdo\Sqlite::ATTR_TRANSACTION_MODE));
var_dump($db->setAttribute(Pdo\Sqlite::ATTR_TRANSACTION_MODE, 9));
var_dump($db->beginTransaction(), $db->inTransaction(), $db->commit());

$plain = new PDO('sqlite::memory:');
var_dump($plain->sqliteCreateFunction('three', fn() => 3), $plain->query('SELECT three()')->fetchColumn());
var_dump($plain->sqliteCreateAggregate('cnt', fn($c, $r) => $r, fn($c, $r) => $r - 1));
var_dump($plain->query("SELECT cnt(x) FROM (SELECT 1 AS x UNION SELECT 2)")->fetchColumn());
var_dump(method_exists($plain, 'sqliteCreateFunction'), method_exists($db, 'createFunction'));
attempt(fn() => (new ReflectionClass('Pdo\Sqlite'))->newInstanceWithoutConstructor()->createFunction('f', 'strlen'));
attempt(fn() => $db->loadExtension(''));
attempt(fn() => $db->loadExtension('/nonexistent/ext.so'));
