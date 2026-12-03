<?php
// php's pdo_stmt.c fetch modes over sqlite: bound columns and parameters by
// reference, PDORow, grouping, class fetches with constructor arguments,
// FETCH_FUNC, key pairs and named duplicates

$db = new PDO('sqlite::memory:');
$db->exec('CREATE TABLE t (id INTEGER, grp TEXT, val TEXT, cls TEXT)');
$db->exec("INSERT INTO t VALUES (1, 'a', 'x', 'Row'), (2, 'a', 'y', NULL), (3, 'b', 'z', 'Nope')");

// bindParam reads the variable at execute(), bindColumn writes it on fetch
$s = $db->prepare('SELECT val FROM t WHERE id = :id');
$id = 0;
$s->bindParam(':id', $id, PDO::PARAM_INT);
$s->bindColumn(1, $val);
foreach ([1, 3] as $id) {
    $s->execute();
    $s->fetch(PDO::FETCH_BOUND);
    var_dump($val);
}
// a string parameter converts the variable bound to it
$n = 2;
$s = $db->prepare('SELECT val FROM t WHERE id = ?');
$s->bindParam(1, $n);
$s->execute();
var_dump($s->fetchColumn(), $n);

// FETCH_LAZY hands out one PDORow per statement
$s = $db->query('SELECT id, val FROM t ORDER BY id');
$row = $s->fetch(PDO::FETCH_LAZY);
var_dump($row);
var_dump($row->val, $row[0], $row['id'], isset($row->val), isset($row->nope), $row->nope ?? 'dflt', $row[9] ?? 'dflt9', empty($row[0]));
foreach (['$row->val = 1;', 'unset($row->val);', '$row[0] = 1;', 'unset($row[0]);'] as $code) {
    try {
        eval($code);
    } catch (Error $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
try {
    new PDORow();
} catch (Throwable $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}

var_dump($db->query('SELECT grp, val FROM t ORDER BY id')->fetchAll(PDO::FETCH_GROUP | PDO::FETCH_COLUMN));
var_dump($db->query('SELECT id, val FROM t ORDER BY id')->fetchAll(PDO::FETCH_KEY_PAIR));
var_dump($db->query('SELECT grp, id, val FROM t ORDER BY id')->fetchAll(PDO::FETCH_UNIQUE | PDO::FETCH_ASSOC));
var_dump($db->query('SELECT id, val, grp AS val FROM t WHERE id = 1')->fetch(PDO::FETCH_NAMED));
var_dump($db->query('SELECT id, val FROM t ORDER BY id')->fetchAll(PDO::FETCH_FUNC, fn($id, $val) => "$id:$val"));

class Row
{
    public $id;
    public $val;
    public function __construct(public string $tag = 'none')
    {
        echo "Row::__construct({$this->tag}, {$this->id})\n";
    }
}
var_dump($db->query('SELECT id, val FROM t WHERE id < 3')->fetchAll(PDO::FETCH_CLASS, 'Row', ['tag' => 'named']));
var_dump($db->query('SELECT id, val FROM t WHERE id = 1')->fetchAll(PDO::FETCH_CLASS | PDO::FETCH_PROPS_LATE, 'Row', ['late']));
// the class from the first column: a missing name keeps the fetch class,
// an unknown one is stdClass
var_dump($db->query('SELECT cls, id FROM t ORDER BY id')->fetchAll(PDO::FETCH_CLASS | PDO::FETCH_CLASSTYPE, 'Row'));
$s = $db->query('SELECT id, val FROM t WHERE id = 2');
var_dump($s->fetchObject('Row', ['obj']));

// the statement's iterator fetches ahead with the default mode
$s = $db->query('SELECT id FROM t ORDER BY id', PDO::FETCH_COLUMN, 0);
foreach ($s as $k => $v) {
    echo "$k => $v\n";
}
var_dump(iterator_to_array($db->query('SELECT val FROM t ORDER BY id', PDO::FETCH_NUM)));

// mode errors
$s = $db->query('SELECT 1');
foreach ([fn() => $s->fetchAll(PDO::FETCH_LAZY), fn() => $s->setFetchMode(PDO::FETCH_CLASS), fn() => $s->setFetchMode(9999), fn() => $s->fetchAll(PDO::FETCH_COLUMN, -1), fn() => $s->fetchAll(PDO::FETCH_CLASS, 'Nope'), fn() => $s->fetch(PDO::FETCH_FUNC)] as $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}
var_dump(pdo_drivers() === PDO::getAvailableDrivers(), in_array('sqlite', pdo_drivers()));
