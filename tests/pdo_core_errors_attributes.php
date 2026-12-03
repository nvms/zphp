<?php
// php's pdo_dbh.c over sqlite: error modes and SQLSTATEs, errorInfo, the
// attribute checks, the statement class, uninitialized objects, the DSN
// rules and the driver classes

function attempt(callable $f): void
{
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
        if ($e instanceof PDOException) var_dump($e->getCode(), $e->errorInfo);
    }
}

$db = new PDO('sqlite::memory:');
$db->exec('CREATE TABLE t (k INTEGER PRIMARY KEY, v TEXT UNIQUE)');
$db->exec("INSERT INTO t VALUES (1, 'a')");

// a constraint is 23000, other errors HY000
attempt(fn() => $db->exec("INSERT INTO t VALUES (2, 'a')"));
attempt(fn() => $db->query('SELECT nope FROM t'));
var_dump($db->errorCode(), $db->errorInfo());

$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_WARNING);
var_dump($db->exec('BOGUS'));
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_SILENT);
$s = $db->prepare("INSERT INTO t VALUES (?, ?)");
var_dump($s->execute([3, 'a']), $s->errorCode(), $s->errorInfo());
var_dump($db->query('SELECT nope'), $db->errorInfo());
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);

// attribute checks
attempt(fn() => $db->setAttribute(PDO::ATTR_ERRMODE, 7));
attempt(fn() => $db->setAttribute(PDO::ATTR_CASE, 'x'));
attempt(fn() => $db->setAttribute(PDO::ATTR_ORACLE_NULLS, 9));
attempt(fn() => $db->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, 0));
attempt(fn() => $db->setAttribute(PDO::ATTR_STRINGIFY_FETCHES, 'yes'));
attempt(fn() => $db->setAttribute(PDO::ATTR_STATEMENT_CLASS, 'Nope'));
attempt(fn() => $db->setAttribute(PDO::ATTR_STATEMENT_CLASS, ['stdClass']));
attempt(fn() => $db->getAttribute(PDO::ATTR_PREFETCH));
var_dump($db->getAttribute(PDO::ATTR_DRIVER_NAME), $db->getAttribute(PDO::ATTR_CASE), $db->getAttribute(PDO::ATTR_STATEMENT_CLASS));

$db->setAttribute(PDO::ATTR_CASE, PDO::CASE_UPPER);
$db->setAttribute(PDO::ATTR_ORACLE_NULLS, PDO::NULL_TO_STRING);
$db->setAttribute(PDO::ATTR_STRINGIFY_FETCHES, true);
var_dump($db->query('SELECT k AS lower_k, NULL AS n FROM t')->fetch(PDO::FETCH_ASSOC));
$db->setAttribute(PDO::ATTR_CASE, PDO::CASE_NATURAL);
$db->setAttribute(PDO::ATTR_ORACLE_NULLS, PDO::NULL_NATURAL);
$db->setAttribute(PDO::ATTR_STRINGIFY_FETCHES, false);

class Stmt extends PDOStatement
{
    public $extra = 'x';
    protected function __construct(public $arg)
    {
        echo "Stmt::__construct($arg)\n";
    }
}
$db->setAttribute(PDO::ATTR_STATEMENT_CLASS, ['Stmt', ['made']]);
$s = $db->query('SELECT 1 AS one');
var_dump($s);
attempt(fn() => $s->queryString = 'again');
$s = $db->prepare('SELECT 2', [PDO::ATTR_STATEMENT_CLASS => ['PDOStatement']]);
var_dump(get_class($s));

// transactions
var_dump($db->inTransaction(), $db->beginTransaction(), $db->inTransaction());
attempt(fn() => $db->beginTransaction());
var_dump($db->rollBack());
attempt(fn() => $db->commit());

// quoting, ids, meta and the parameter dump
var_dump($db->quote("it's"), $db->lastInsertId());
attempt(fn() => $db->quote("a\0b"));
$s = $db->prepare('SELECT k, v FROM t WHERE k = :k');
$s->bindValue(':k', 1, PDO::PARAM_INT);
$s->execute();
var_dump($s->getColumnMeta(0), $s->columnCount(), $s->rowCount());
attempt(fn() => $s->getColumnMeta(-1));
$s->debugDumpParams();
attempt(fn() => $s->bindValue(0, 1));
attempt(fn() => $s->bindValue('', 1));

// objects nothing constructed
class MyPDO extends PDO
{
    public function __construct()
    {
    }
}
attempt(fn() => (new MyPDO())->exec('SELECT 1'));
attempt(fn() => (new ReflectionClass('PDOStatement'))->newInstance()->fetch());

// DSNs and driver classes
attempt(fn() => new PDO('nope'));
attempt(fn() => new PDO('nodriver:x'));
attempt(fn() => new Pdo\Mysql('sqlite::memory:'));
var_dump(get_class(PDO::connect('sqlite::memory:')), get_class(Pdo\Sqlite::connect('sqlite::memory:')));
attempt(fn() => new PDO('sqlite::memory:', null, null, [PDO::ATTR_ERRMODE => 99]));
attempt(fn() => PDO::connect('sqlite::memory:', null, null, [PDO::ATTR_STATEMENT_CLASS => 'x']));
var_dump((new PDO('sqlite::memory:', null, null, [PDO::ATTR_PERSISTENT => true]))->getAttribute(PDO::ATTR_PERSISTENT));
