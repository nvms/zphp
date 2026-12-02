<?php
// the php, php_binary and php_serialize serializers: references between
// session variables, objects, keys they can't write, and data they can't
// read destroying the session
ob_start();
set_error_handler(function ($no, $str) {
    echo "[$no] $str\n";
    return true;
});
ini_set('session.gc_probability', '0');
ini_set('session.save_path', sys_get_temp_dir());

class Point
{
    public $x = 1;
    protected $y = 2;
    private $z = 3;
    public function __wakeup() { echo "wakeup\n"; }
}

foreach (['php', 'php_binary', 'php_serialize'] as $handler) {
    echo "== $handler\n";
    ini_set('session.serialize_handler', $handler);
    session_start();
    $list = [1, 2];
    $_SESSION['list'] = $list;
    $_SESSION['alias'] = &$_SESSION['list'];
    $_SESSION['p'] = new Point;
    $_SESSION['same'] = $_SESSION['p'];
    $_SESSION['f'] = 1.5;
    $_SESSION['n'] = null;
    $_SESSION[7] = 'numeric';
    $encoded = session_encode();
    var_dump(bin2hex($handler === 'php_binary' ? $encoded : '') === '' ? $encoded : bin2hex($encoded));
    session_unset();
    var_dump(session_decode($encoded));
    var_dump($_SESSION);
    $_SESSION['alias'][] = 3;
    var_dump($_SESSION['list']);
    var_dump(session_decode('garbage'), session_status(), $_SESSION);
}

// a key php can't write with its default serializer
ini_set('session.serialize_handler', 'php');
session_start();
$_SESSION['a|b'] = 1;
var_dump(session_encode());
$_SESSION = ['ok' => 1];
var_dump(session_encode());
// an object that can't be serialized
$_SESSION['c'] = function () {};
try {
    var_dump(session_encode());
} catch (Exception $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
session_abort();

// a long key php_binary leaves out, and decoding into the running session
ini_set('session.serialize_handler', 'php_binary');
session_start();
$_SESSION[str_repeat('k', 130)] = 1;
$_SESSION['short'] = 2;
var_dump(bin2hex(session_encode()));
$_SESSION['kept'] = true;
var_dump(session_decode("\x01aR:1;"), $_SESSION);
session_destroy();

// php_serialize writes the whole array, numeric keys too
ini_set('session.serialize_handler', 'php_serialize');
session_start();
$_SESSION = [5 => 'five', 'x' => ['y' => 'z']];
var_dump(session_encode());
var_dump(session_decode('i:5;'), $_SESSION);
var_dump(session_decode(''), $_SESSION);
session_destroy();
var_dump(session_encode());
