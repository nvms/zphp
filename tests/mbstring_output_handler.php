<?php
// mb_output_handler converts the output from the internal encoding to
// mbstring.http_output when the content type matches
// mbstring.http_output_conv_mimetypes, as an ob_start() callback, from the
// output_handler ini setting, and called directly

$cases = [
    ['-d output_encoding=EUC-JP', 'header("Content-Type: text/html"); ob_start(); ob_start("mb_output_handler"); echo "テスト"; ob_end_flush(); echo bin2hex(ob_get_clean()), "\n";'],
    ['-d output_encoding=EUC-JP', 'header("Content-Type: image/png"); ob_start(); ob_start("mb_output_handler"); echo "テスト"; ob_end_flush(); echo bin2hex(ob_get_clean()), "\n";'],
    ['-d output_encoding=SJIS -d mbstring.http_output_conv_mimetypes=png', 'header("Content-Type: image/png"); ob_start(); ob_start("mb_output_handler"); echo "テスト"; ob_end_flush(); echo bin2hex(ob_get_clean()), "\n";'],
    ['-d output_encoding=SJIS', 'ob_start(); ob_start("mb_output_handler"); echo "テスト"; ob_end_flush(); echo bin2hex(ob_get_clean()), "\n";'],
    ['-d output_encoding=SJIS', 'echo "x\n"; echo bin2hex(mb_output_handler("テスト", PHP_OUTPUT_HANDLER_START | PHP_OUTPUT_HANDLER_FINAL)), "\n"; print_r(ob_list_handlers());'],
    ['-d output_handler=mb_output_handler -d output_encoding=pass', 'var_dump(mb_http_output(), "\xff"); print_r(ob_list_handlers()); ob_end_flush(); ob_start("mb_output_handler"); mb_http_output("UTF-8"); var_dump("\xff"); ob_end_flush();'],
    ['-d output_handler=mb_output_handler -d mbstring.http_output=HTML-ENTITIES', 'echo "äö€ &amp;", "\n";'],
    ['-d output_buffering=4096', 'print_r(ob_get_status()); echo "buffered\n";'],
];
// each case runs from a file: windows' shell can't pass php code through -r
$file = sys_get_temp_dir() . '/zphp-mb-output-handler-' . getmypid() . '.php';
foreach ($cases as [$ini, $code]) {
    file_put_contents($file, "<?php " . $code);
    $base = str_contains($ini, "output_buffering") ? "" : "-d output_buffering=0";
    $out = shell_exec(escapeshellarg(PHP_BINARY) . " -d error_reporting=0 -d display_errors=1 $base $ini " . escapeshellarg($file) . " 2>&1");
    echo $ini, "\n", $out, "\n";
}
unlink($file);
