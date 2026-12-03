<?php
// a process the script opened and never closed keeps running after the
// script ends: php waits for it without blocking at shutdown, never kills it
$marker = sys_get_temp_dir() . '/zphp_outlives_' . getmypid();
@unlink($marker);
$inner = '$p = proc_open(["sh", "-c", "sleep 0.5; echo done > ' . $marker . '"], [], $pipes);'
    . ' register_shutdown_function(function () use ($p) { var_dump(is_resource($p)); });'
    . ' echo "inner exits\n";';
passthru(escapeshellarg(PHP_BINARY) . ' -r ' . escapeshellarg($inner));
for ($i = 0; $i < 200 && !file_exists($marker); $i++) usleep(50000);
var_dump(file_exists($marker));
@unlink($marker);
