<?php
// mbstring's ini handlers at startup: deprecations and warnings come in the
// order the module declares its settings, and refused values fall back to
// the defaults

$cases = [
    '-d mbstring.detect_order=DETECT_ORDER -d mbstring.http_input=HTTP_INPUT -d mbstring.http_output=HTTP_OUTPUT -d mbstring.internal_encoding=UNKNOWN_ENCODING',
    '-d mbstring.internal_encoding=BAD',
    '-d mbstring.language=Japanese -d mbstring.substitute_character=0x3013',
    '-d mbstring.language=klingon -d mbstring.substitute_character=long',
    '-d internal_encoding=SJIS -d output_encoding=EUC-JP',
    '-d default_charset=ISO-8859-1',
    '-d default_charset= -d internal_encoding=',
    '-d mbstring.detect_order="UTF-8, SJIS, auto" -d mbstring.strict_detection=1',
];
$code = 'var_dump(mb_internal_encoding(), mb_http_output(), mb_language(), mb_detect_order(), mb_substitute_character(), mb_get_info("strict_detection"), mb_http_input("I"));';
foreach ($cases as $ini) {
    $out = shell_exec(PHP_BINARY . " -d error_reporting=-1 -d display_errors=1 -d display_startup_errors=1 -d log_errors=0 -d output_buffering=0 $ini -r " . escapeshellarg($code) . " 2>&1");
    echo $ini, "\n", $out, "\n";
}
