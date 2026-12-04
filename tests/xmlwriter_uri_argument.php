<?php
// the uri is a path argument: a NUL byte or an empty one is refused before
// any file is opened
$dir = sys_get_temp_dir() . '/zphp_xw_uri_' . getmypid();
mkdir($dir);
$cwd = getcwd();
chdir($dir);
foreach (["a\0b", ''] as $uri) {
    foreach ([fn() => xmlwriter_open_uri($uri), fn() => (new XMLWriter())->openUri($uri), fn() => XMLWriter::toUri($uri)] as $f) {
        try {
            var_dump($f());
        } catch (ValueError $e) {
            echo $e->getMessage(), "\n";
        }
    }
}
var_dump(scandir($dir));
// windows can't remove the working directory
chdir($cwd);
rmdir($dir);
