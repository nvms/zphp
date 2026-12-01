<?php
// zend.multibyte reads scripts in any of mbstring's encodings: a script the
// lexer can read keeps its bytes and has its literals converted, one it
// can't is read through UTF-8, and __COMPILER_HALT_OFFSET__ stays an offset
// into the file as written

$dir = sys_get_temp_dir() . '/zphp_mb_zend_multibyte_' . getmypid();
@mkdir($dir);
$body = '<?php var_dump(bin2hex("テスト"), strlen("日本語"), substr(file_get_contents(__FILE__), __COMPILER_HALT_OFFSET__)); __halt_compiler();tail';
$cases = [
    ['EUC-JP', 'EUC-JP', 'UTF-8'],
    ['SJIS', 'SJIS', 'UTF-8'],
    ['SJIS', 'SJIS', 'SJIS'],
    ['EUC-JP', 'EUC-JP', 'EUC-JP'],
    ['UTF-8', 'UTF-8', 'EUC-JP'],
    ['UTF-8', 'UTF-8', 'ISO-8859-1'],
    ['GB18030', 'GB18030', 'UTF-8'],
    ['BIG-5', 'BIG-5', 'UTF-8'],
    ['UTF-16LE', 'UTF-16LE', 'UTF-8'],
];
foreach ($cases as $i => [$file_enc, $script_enc, $internal]) {
    $path = "$dir/s$i.php";
    file_put_contents($path, mb_convert_encoding($body, $file_enc, 'UTF-8'));
    $out = shell_exec(PHP_BINARY . " -d zend.multibyte=1 -d zend.script_encoding=$script_enc -d internal_encoding=$internal -d output_buffering=0 -d error_reporting=-1 -d display_errors=1 -d log_errors=0 " . escapeshellarg($path) . " 2>&1");
    echo "$file_enc as $script_enc into $internal: ", bin2hex($out), "\n";
    unlink($path);
}
rmdir($dir);
