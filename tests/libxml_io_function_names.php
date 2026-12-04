<?php
// libxml opens files through php's streams on behalf of the dom method
// that called it: the stream layer's warnings and the user callbacks'
// errors name that method, and a file open_basedir hides is skipped
// quietly when libxml only probes for it (an external entity)

set_error_handler(function ($no, $msg) {
    echo "error $no: $msg\n";
    return true;
});

$xml = <<<XML
<!DOCTYPE foo PUBLIC "-//FOO/BAR" "http://example.com/foobar">
<foo>bar</foo>
XML;
$dd = new DOMDocument;
$dd->loadXML($xml);
libxml_set_external_entity_loader(function ($a, $b, $c, $d) {});
try {
    var_dump($dd->validate());
} catch (Throwable $e) {
    echo $e::class, ': ', preg_replace('/\{closure:.*\}/', '{closure}', $e->getMessage()), "\n";
}
libxml_set_external_entity_loader(null);

$child = <<<'PHP'
<?php
$base = $argv[1];
set_error_handler(function ($no, $msg) use ($base) {
    echo "error $no: ", str_replace($base, 'BASE', $msg), "\n";
    return true;
});

$doc = new DOMDocument;
$doc->appendChild($doc->createTextNode('hello'));
var_dump($doc->save("$base/out.xml"));

libxml_use_internal_errors(true);
$doc = new DOMDocument;
$doc->resolveExternals = true;
$doc->substituteEntities = true;
$doc->loadXML(<<<XML
<!DOCTYPE doc [
    <!ENTITY file SYSTEM "file://$base/secret">
]>
<doc>&file;</doc>
XML);
var_dump($doc->documentElement?->textContent);
var_dump(count(libxml_get_errors()) > 0);
libxml_clear_errors();
libxml_use_internal_errors(false);

$doc = new DOMDocument;
$doc->appendChild($doc->createElement('ok'));
var_dump($doc->save("$base/inner/out.xml"));
PHP;

$base = sys_get_temp_dir() . '/zphp_libxml_io_' . getmypid();
mkdir("$base/inner", 0777, true);
file_put_contents("$base/secret", 'blah');
file_put_contents("$base/child.php", $child);
$php = escapeshellarg(PHP_BINARY);
echo shell_exec("$php -d open_basedir=" . escapeshellarg("$base/inner") . ' ' . escapeshellarg("$base/child.php") . ' ' . escapeshellarg($base));
var_dump(file_exists("$base/out.xml"));
echo file_get_contents("$base/inner/out.xml");
unlink("$base/inner/out.xml");
unlink("$base/child.php");
unlink("$base/secret");
rmdir("$base/inner");
rmdir($base);
