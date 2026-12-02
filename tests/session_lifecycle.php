<?php
// when the session is written: the shutdown function session_set_save_handler()
// registers, the request's end after destructors and output buffers, a
// handler that exits or throws there; session.auto_start and the SID
// constant, run in a child with their settings
$dir = sys_get_temp_dir() . '/zphp_sess_lifecycle';
@mkdir($dir);
$php = escapeshellarg(PHP_BINARY);
$flags = "-n -d error_reporting=32767 -d display_errors=1 -d session.gc_probability=0 -d session.save_path=$dir";

$scripts = [
    'shutdown order' => <<<'PHP'
<?php
ob_start(function ($s) { return $s . "[ob end]\n"; });
class H extends SessionHandler {
    public function write(string $id, string $data): bool { echo "write $data\n"; return true; }
    public function close(): bool { echo "close\n"; return true; }
    public function open(string $p, string $n): bool { return true; }
    public function read(string $id): string|false { return ''; }
}
class D { function __destruct() { echo "destruct\n"; } }
$d = new D;
register_shutdown_function(function () { echo "shutdown 1\n"; });
session_set_save_handler(new H, %s);
register_shutdown_function(function () { echo "shutdown 2, status ", session_status(), "\n"; });
session_start();
$_SESSION['k'] = 'v';
echo "end\n";
PHP,
    'exit in write' => <<<'PHP'
<?php
class H extends SessionHandler {
    public function open(string $p, string $n): bool { return true; }
    public function read(string $id): string|false { return ''; }
    public function write(string $id, string $data): bool { echo "write\n"; exit("bye\n"); }
    public function close(): bool { echo "close\n"; return true; }
}
ob_start();
session_set_save_handler(new H);
session_start();
session_write_close();
echo "not reached\n";
PHP,
    'throw at the end of the request' => <<<'PHP'
<?php
class H extends SessionHandler {
    public function open(string $p, string $n): bool { return true; }
    public function read(string $id): string|false { return ''; }
    public function write(string $id, string $data): bool { echo "write\n"; throw new Exception("no"); }
    public function create_sid(): string { return 'fixed0123456789fixed'; }
    public function close(): bool { echo "close\n"; return true; }
}
ob_start();
session_set_save_handler(new H, false);
session_start();
echo "end\n";
PHP,
    'auto start' => <<<'PHP'
<?php
var_dump(session_status(), session_start(), isset($_SESSION));
var_dump(ini_get('session.auto_start'), ini_set('session.auto_start', '0'));
PHP,
    'sid' => <<<'PHP'
<?php
ob_start();
session_start();
var_dump(SID === '', defined('SID'));
session_write_close();
ini_set('session.use_only_cookies', '0');
ini_set('session.use_cookies', '0');
session_start();
var_dump(strlen(SID) > 10, str_starts_with(SID, 'PHPSESSID='));
PHP,
    'trans sid' => <<<'PHP'
<?php
ob_start();
session_id('abcdef0123456789abcdef0123456789');
session_start();
echo '<a href="page.php">link</a> <form action="x"><input name="a"></form>', "\n";
ob_end_flush();
PHP,
];

foreach ($scripts as $name => $code) {
    $variants = $name === 'shutdown order' ? ['true', 'false'] : [''];
    foreach ($variants as $variant) {
        echo "== $name $variant\n";
        $file = "$dir/script.php";
        file_put_contents($file, sprintf($code, $variant));
        $extra = match ($name) {
            'auto start' => '-d session.auto_start=1',
            'trans sid' => '-d session.use_trans_sid=1 -d session.use_only_cookies=0 -d session.use_cookies=0 -d session.use_strict_mode=0',
            default => '',
        };
        $out = shell_exec("$php $flags $extra " . escapeshellarg($file) . ' 2>&1');
        echo str_replace($dir, 'DIR', $out);
    }
}
array_map('unlink', glob("$dir/*"));
rmdir($dir);
