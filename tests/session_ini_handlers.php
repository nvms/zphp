<?php
// the session.* settings go through php's handlers: refused values, the
// setters' checks, session_start()'s options, cookie parameters, the cache
// limiter and what a running session or sent headers refuse
ob_start();
set_error_handler(function ($no, $str) {
    echo "[$no] ", preg_replace('/\((started|sent) from .* on line \d+\)/', '($1 from FILE)', $str), "\n";
    return true;
});
ini_set('session.gc_probability', '0');
ini_set('session.gc_divisor', '100');
ini_set('session.save_path', sys_get_temp_dir());

function show(string $what, callable $f) {
    try {
        $r = $f();
        echo "$what: ", var_export($r, true), "\n";
    } catch (Throwable $e) {
        echo "$what: ", get_class($e), ': ', $e->getMessage(), "\n";
    }
}

foreach ([
    ['session.name', ''], ['session.name', '123'], ['session.name', 'a.b'], ['session.name', "a\0b"], ['session.name', 'Good'],
    ['session.cookie_lifetime', 'abc'], ['session.cookie_lifetime', '-1'], ['session.cookie_lifetime', '99999999999999999999'], ['session.cookie_lifetime', '1.5'], ['session.cookie_lifetime', '100'],
    ['session.cookie_samesite', 'Bogus'], ['session.cookie_samesite', 'strict'], ['session.cookie_samesite', ''],
    ['session.cookie_path', "/a\0b"], ['session.cookie_domain', 'example.com'],
    ['session.gc_probability', '-1'], ['session.gc_divisor', '0'], ['session.gc_maxlifetime', '10x'],
    ['session.serialize_handler', 'nope'], ['session.serialize_handler', 'php_binary'],
    ['session.save_handler', 'nope'], ['session.save_handler', 'files'],
    ['session.sid_length', '10'], ['session.sid_length', '40'], ['session.sid_bits_per_character', '7'], ['session.sid_bits_per_character', '5'],
    ['session.auto_start', '1'], ['session.upload_progress.freq', '5'],
    ['session.save_path', "/tmp/\0x"], ['session.referer_check', ''],
] as [$name, $value]) {
    show("ini_set($name, " . var_export($value, true) . ")", fn() => ini_set($name, $value));
    echo "  now: ", var_export(ini_get($name), true), "\n";
}
show('ini_restore', fn() => ini_restore('session.name'));
var_dump(ini_get('session.name'), session_name());

show('session_name null byte', fn() => session_name("a\0b"));
show('session_name', fn() => session_name('Other'));
show('session_name', fn() => session_name());
show('cache_limiter', fn() => session_cache_limiter('private'));
show('cache_limiter', fn() => session_cache_limiter());
show('cache_expire', fn() => session_cache_expire(30));
show('cache_expire', fn() => session_cache_expire());

show('cookie params', fn() => session_set_cookie_params(60, '/p', 'example.org', true, false));
var_dump(session_get_cookie_params());
show('cookie params array', fn() => session_set_cookie_params(['lifetime' => '120', 'samesite' => 'None', 'partitioned' => true, 'bogus' => 1, 5 => 1]));
show('cookie params array + path', fn() => session_set_cookie_params([], '/x'));
show('cookie params empty', fn() => session_set_cookie_params(['bogus' => 1]));
show('cookie params bad lifetime', fn() => session_set_cookie_params(['lifetime' => 'soon']));
var_dump(session_get_cookie_params());
session_set_cookie_params(['partitioned' => false, 'secure' => false]);

show('start with options', fn() => session_start(['name' => 'Opt', 'cache_limiter' => '', 'bogus' => 'x', 'gc_divisor' => 0, 'read_and_close' => '1']));
var_dump(session_status(), session_name());
show('start bad option', fn() => session_start(['name' => 1.5]));
show('start numeric key', fn() => session_start([1]));
show('start read_and_close', fn() => session_start(['read_and_close' => 'soon']));

session_start();
foreach (['session_name' => 'x', 'session_save_path' => '/tmp', 'session_module_name' => 'files', 'session_cache_limiter' => 'public', 'session_cache_expire' => 5, 'session_id' => 'abc'] as $f => $arg) {
    show("$f while active", fn() => $f($arg));
}
show('ini_set while active', fn() => ini_set('session.use_cookies', '0'));
show('cookie params while active', fn() => session_set_cookie_params(5));
show('set_save_handler while active', fn() => session_set_save_handler(new SessionHandler));
show('start again', fn() => session_start());
show('decode', fn() => session_decode('a|i:1;'));
var_dump($_SESSION);
session_destroy();
show('gc without session', fn() => session_gc());
show('regenerate without session', fn() => session_regenerate_id());
show('decode without session', fn() => session_decode('a|i:1;'));
show('destroy without session', fn() => session_destroy());
show('write_close without session', fn() => session_write_close());
show('abort without session', fn() => session_abort());
show('reset without session', fn() => session_reset());
show('unset without session', fn() => session_unset());

ini_set('session.use_cookies', '0');
show('cookie params without cookies', fn() => session_set_cookie_params(5));
ini_set('session.use_cookies', '1');

// once output went out, nothing more can change
ob_end_flush();
echo "output\n";
show('ini_set after output', fn() => ini_set('session.name', 'Late'));
show('session_name after output', fn() => session_name('Late'));
show('start after output', fn() => session_start());
show('cache_limiter after output', fn() => session_cache_limiter('public'));
show('cache_expire after output', fn() => session_cache_expire(1));
show('id after output', fn() => session_id('abc'));
var_dump(session_status());
