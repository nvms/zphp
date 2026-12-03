<?php
// openssl_spki_* (signed public key and challenge) and openssl_pkcs12_*
// (a certificate, its key and extra certificates in one protected bundle)
$dir = __DIR__ . '/fixtures/openssl';
$leafKey = openssl_pkey_get_private(file_get_contents("$dir/leaf.key"));
$leafPem = file_get_contents("$dir/leaf.pem");
$caPem = file_get_contents("$dir/ca.pem");

foreach ([OPENSSL_ALGO_SHA256, OPENSSL_ALGO_SHA1, OPENSSL_ALGO_MD5] as $algo) {
    $full = openssl_spki_new($leafKey, "challenge $algo", $algo);
    $spkac = substr($full, 6);
    var_dump(substr($full, 0, 6), openssl_spki_verify($spkac), openssl_spki_verify($full));
    var_dump(openssl_spki_export_challenge($spkac));
    var_dump(openssl_spki_export($spkac) === openssl_pkey_get_details($leafKey)['key']);
}
$spkac = substr(openssl_spki_new($leafKey, "binary\0challenge"), 6);
var_dump(bin2hex(openssl_spki_export_challenge($spkac)));
// line breaks in the base64 are dropped
$wrapped = chunk_split($spkac, 64, "\r\n");
var_dump(openssl_spki_verify($wrapped), openssl_spki_export_challenge($wrapped) === "binary\0challenge");
$broken = substr($spkac, 0, 40) . 'AAAA' . substr($spkac, 44);
var_dump(openssl_spki_verify($broken));
var_dump(openssl_spki_verify(""), openssl_spki_export("\n\r"), openssl_spki_export_challenge("!!!"));
var_dump(openssl_spki_new($leafKey, "x", 999));
var_dump(openssl_spki_new(openssl_pkey_get_public($leafPem), "x"));

// pkcs12
var_dump(openssl_pkcs12_export($leafPem, $p12, $leafKey, "secret", ['friendly_name' => 'zphp leaf', 'extracerts' => [$caPem, openssl_x509_read($caPem)]]));
var_dump(openssl_pkcs12_read($p12, $certs, "secret"));
var_dump(array_keys($certs), $certs['cert'] === $leafPem, $certs['extracerts'] === [$caPem, $caPem]);
var_dump(openssl_pkey_get_details(openssl_pkey_get_private($certs['pkey']))['key'] === openssl_pkey_get_details($leafKey)['key']);
var_dump(openssl_pkcs12_read($p12, $wrong, "wrong"), isset($wrong));
var_dump(openssl_pkcs12_read("garbage", $wrong, "secret"));

var_dump(openssl_pkcs12_export($leafPem, $p12, $leafKey, "", ['extracerts' => $caPem]));
var_dump(openssl_pkcs12_read($p12, $certs, ""), count($certs['extracerts']));
var_dump(openssl_pkcs12_export($leafPem, $p12, $leafKey, "pw", ['friendly_name' => 5]));
openssl_pkcs12_read($p12, $certs, "pw");
var_dump(array_keys($certs));

$file = sys_get_temp_dir() . '/zphp_openssl_p12_' . getmypid() . '.p12';
var_dump(openssl_pkcs12_export_to_file(openssl_x509_read($leafPem), $file, "file://$dir/leaf.key", "secret"));
var_dump(openssl_pkcs12_read(file_get_contents($file), $certs, "secret"), $certs['cert'] === $leafPem);
unlink($file);
var_dump(openssl_pkcs12_export_to_file($leafPem, "$dir/no/such/dir/x.p12", $leafKey, "secret"));
var_dump(openssl_pkcs12_export($leafPem, $p12, file_get_contents("$dir/ca.key"), "secret"));
var_dump(openssl_pkcs12_export_to_file($leafPem, $file, file_get_contents("$dir/ca.key"), "secret"));
var_dump(openssl_pkcs12_export("garbage", $p12, $leafKey, "secret"));
var_dump(openssl_pkcs12_export($leafPem, $p12, "garbage", "secret"));

foreach ([fn() => openssl_spki_new("key", "x"), fn() => openssl_spki_verify([]), fn() => openssl_pkcs12_export($leafPem, $p12, $leafKey, "pw", ['extracerts' => ["file://a\0b"]]), fn() => openssl_pkcs12_read($p12, $c)] as $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}

class Typed {
    public string $out = "";
}
$t = new Typed;
try {
    openssl_pkcs12_export($leafPem, $p12, $leafKey, "pw");
    openssl_pkcs12_read($p12, $t->out, "pw");
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
