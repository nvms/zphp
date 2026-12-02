<?php
// the files save handler: save_path's "N;MODE;/path" form, file modes,
// garbage collection, locking, read_and_close, regeneration and ids
ob_start();
set_error_handler(function ($no, $str) {
    echo "[$no] ", str_replace(sys_get_temp_dir(), 'TMP', preg_replace('/[0-9a-v]{32}/', 'ID', $str)), "\n";
    return true;
});
ini_set('session.gc_probability', '0');
$base = sys_get_temp_dir() . '/zphp_sess_files';
function rrmdir($d) {
    foreach (glob("$d/*") as $f) is_dir($f) ? rrmdir($f) : unlink($f);
    rmdir($d);
}
// what an interrupted run left
if (is_dir($base)) rrmdir($base);
mkdir($base);

// one level of subdirectories, files created with mode 0640
umask(0);
foreach (str_split('0123456789abcdef') as $c) mkdir("$base/$c");
session_save_path("1;640;$base");
session_start();
$id = session_id();
$_SESSION['x'] = 'depth';
session_write_close();
$file = "$base/{$id[0]}/sess_$id";
var_dump(is_file($file), decoct(fileperms($file) & 0777), file_get_contents($file));

// an expired session is collected, a fresh one kept
$old = "$base/a/sess_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
file_put_contents($old, 'x|i:1;');
touch($old, time() - 5000);
session_id($id);
session_start();
var_dump(session_gc(), is_file($old), is_file($file));
session_write_close();

// read_and_close leaves no lock and writes nothing
session_id($id);
var_dump(session_start(['read_and_close' => true]), session_status(), $_SESSION);
$_SESSION['x'] = 'changed';
$fp = fopen($file, 'r');
var_dump(flock($fp, LOCK_EX | LOCK_NB));
fclose($fp);
session_id($id);
session_start();
var_dump($_SESSION['x']);
// the lock is held while the session is open
$fp = fopen($file, 'r');
var_dump(flock($fp, LOCK_EX | LOCK_NB));
session_write_close();
var_dump(flock($fp, LOCK_EX | LOCK_NB));
fclose($fp);

// regenerating keeps the data under a new id, optionally deleting the old file
session_id($id);
session_start();
var_dump(session_regenerate_id(true));
$new = session_id();
var_dump($new !== $id, strlen($new), is_file($file));
session_write_close();
var_dump(is_file("$base/{$new[0]}/sess_$new"));

// strict mode: an unknown id is replaced
session_save_path($base);
session_id('zzzzzzzzzzzzzzzzzzzzzzzzzzzz');
session_start();
var_dump(session_id() !== 'zzzzzzzzzzzzzzzzzzzzzzzzzzzz');
session_abort();
ini_set('session.use_strict_mode', '0');
session_id('zzzzzzzzzzzzzzzzzzzzzzzzzzzz');
session_start();
var_dump(session_id());
session_destroy();

// ids the handler refuses
session_id('bad id!');
var_dump(session_start(), strlen(session_id()));
session_abort();
session_id("a\0b");
var_dump(session_start(), session_id());

var_dump(strlen(session_create_id()), strlen(session_create_id('pre-')), session_create_id('bad!'));
var_dump(preg_match('/^[0-9a-v]{32}$/', session_create_id()));
try {
    session_create_id(str_repeat('a', 257));
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

// a missing directory
session_save_path("$base/missing");
session_id('');
var_dump(session_start(), session_status());
session_save_path("x;y;z;$base");
var_dump(session_start());
session_abort();

rrmdir($base);
