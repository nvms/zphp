<?php
// an object's property table doubles at php's sizes even where zphp's own
// storage has room, and memory_limit checks each doubling: decoding an
// object of 128K keys runs out under 10M as in php
ini_set('memory_limit', '10M');
ini_set('log_errors', '0');
register_shutdown_function(function () {
    // the exact request depends on what else the script holds
    $e = error_get_last();
    echo $e ? preg_replace('/\(tried to allocate \d+ bytes\)/', '(tried to allocate N bytes)', $e['message']) . " on line {$e['line']}" : 'no error', "\n";
});
$chunks = [];
for ($i = 1; $i < 128 * 1024; $i++) {
    $chunks[$i % 64] = isset($chunks[$i % 64]) ? $chunks[$i % 64] . ',"k' . $i . '":0' : '"k' . $i . '":0';
}
$json = '{' . implode(',', $chunks) . '}';

$o = json_decode($json);
echo "decoded ", count((array) $o), "\n";
