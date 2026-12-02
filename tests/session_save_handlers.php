<?php
// user save handlers: php's call order through SessionHandlerInterface and
// SessionHandler subclasses, return value checks, strict mode validation,
// lazy_write's updateTimestamp, and the errors of a handler used wrongly
ob_start();
set_error_handler(function ($no, $str) {
    echo "[$no] ", preg_replace('/[0-9a-v]{32}/', 'ID', $str), "\n";
    return true;
});
$dir = sys_get_temp_dir() . '/zphp_sess_handlers';
// what an interrupted run left
if (is_dir($dir)) {
    array_map('unlink', glob("$dir/*"));
    rmdir($dir);
}
mkdir($dir);
ini_set('session.gc_probability', '0');

class Store implements SessionHandlerInterface, SessionIdInterface, SessionUpdateTimestampHandlerInterface
{
    public array $data = [];
    public array $log = [];
    private int $n = 0;
    public function open(string $path, string $name): bool { $this->log[] = "open $name"; return true; }
    public function close(): bool { $this->log[] = 'close'; return true; }
    public function read(string $id): string|false { $this->log[] = "read $id"; return $this->data[$id] ?? ''; }
    public function write(string $id, string $data): bool { $this->log[] = "write $id $data"; $this->data[$id] = $data; return true; }
    public function destroy(string $id): bool { $this->log[] = "destroy $id"; unset($this->data[$id]); return true; }
    public function gc(int $max): int|false { $this->log[] = "gc $max"; return 3; }
    public function create_sid(): string { $this->log[] = 'create_sid'; return 'sid' . ++$this->n; }
    public function validateId(string $id): bool { $this->log[] = "validateId $id"; return isset($this->data[$id]); }
    public function updateTimestamp(string $id, string $data): bool { $this->log[] = "updateTimestamp $id"; return true; }
    public function flush(): void { echo implode("\n", $this->log), "\n--\n"; $this->log = []; }
}

$s = new Store;
var_dump(session_set_save_handler($s, false));
var_dump(ini_get('session.save_handler'), session_module_name());
session_id('unknown');
var_dump(session_start(), session_id());
$_SESSION['a'] = 1;
var_dump(session_gc());
session_write_close();
$s->flush();

// the same data again: lazy_write touches instead of writing
session_id('sid1');
session_start();
var_dump($_SESSION);
session_write_close();
$s->flush();

session_start();
$_SESSION['b'] = [1, 2];
var_dump(session_regenerate_id(true), session_id());
session_write_close();
$s->flush();

session_start();
var_dump(session_destroy());
$s->flush();

session_start();
session_abort();
session_start();
var_dump(session_reset());
session_write_close();
$s->flush();

// return values that aren't bool
class Odd extends Store
{
    public $ret;
    public function write(string $id, string $data): bool { return parent::write($id, $data); }
    public function close(): bool { parent::close(); return $this->ret; }
}
$o = new Odd;
session_set_save_handler($o, false);
foreach ([0, -1, 'yes'] as $ret) {
    $o->ret = $ret;
    session_start();
    try {
        var_dump(session_write_close());
    } catch (TypeError $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}

// SessionHandler wraps the files handler
class Files extends SessionHandler
{
    public function open(string $path, string $name): bool { echo "open\n"; return parent::open($path, $name); }
    public function read(string $id): string|false { echo "read\n"; return parent::read($id); }
    public function write(string $id, string $data): bool { echo "write $data\n"; return parent::write($id, $data); }
    public function close(): bool { echo "close\n"; return parent::close(); }
}
session_save_path($dir);
session_set_save_handler(new Files, false);
session_start();
$id = session_id();
$_SESSION['files'] = 'yes';
session_write_close();
session_id($id);
session_start();
var_dump($_SESSION, is_file("$dir/sess_$id"));
session_write_close();

$h = new SessionHandler;
foreach (['open' => ['a', 'b'], 'read' => ['x'], 'close' => [], 'create_sid' => [], 'validateId' => ['x']] as $m => $args) {
    try {
        var_dump($h->$m(...$args));
    } catch (Error $e) {
        echo $m, ': ', get_class($e), ': ', $e->getMessage(), "\n";
    }
}

// a handler that throws
class Throws extends Store
{
    public function read(string $id): string|false { throw new RuntimeException("read failed"); }
}
session_set_save_handler(new Throws, false);
try {
    session_start();
} catch (RuntimeException $e) {
    echo 'caught: ', $e->getMessage(), "\n";
}
var_dump(session_status());

// procedural handlers, and a recursive call
session_set_save_handler(
    fn($p, $n) => true,
    fn() => true,
    function ($id) { var_dump(session_status()); return ''; },
    fn($id, $d) => true,
    fn($id) => true,
    fn($m) => 0,
);
var_dump(ini_get('session.save_handler'));
session_start();
var_dump(session_write_close());

try {
    session_set_save_handler('nope', 'close');
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
try {
    session_set_save_handler('a', 'b', 'c');
} catch (ArgumentCountError $e) {
    echo $e->getMessage(), "\n";
}
try {
    ini_set('session.save_handler', 'user');
} finally {
    var_dump(ini_get('session.save_handler'));
}
var_dump(session_module_name('nope'));
try {
    session_module_name('user');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
array_map('unlink', glob("$dir/*"));
rmdir($dir);
