<?php
// openssl_x509_*: reading, parsing, fingerprints, exports, key checks,
// signature checks and purposes, over fixed fixture certificates
$dir = __DIR__ . '/fixtures/openssl';
$leafPem = file_get_contents("$dir/leaf.pem");
$caPem = file_get_contents("$dir/ca.pem");

$leaf = openssl_x509_read($leafPem);
var_dump($leaf);
var_dump(openssl_x509_read($leaf) == $leaf, openssl_x509_read($leaf) === $leaf);
var_dump(openssl_x509_read("file://$dir/leaf.pem") instanceof OpenSSLCertificate);
var_dump(@openssl_x509_read("not a certificate"));
var_dump(openssl_x509_read("not a certificate"));
var_dump(openssl_x509_read("file://$dir/missing.pem"));

$parsed = openssl_x509_parse($leaf);
var_dump($parsed);
var_dump($parsed === openssl_x509_parse($leafPem));
$long = openssl_x509_parse("file://$dir/leaf.pem", false);
var_dump($long['subject'], $long['issuer'], $long['purposes'][1], $long['signatureTypeLN']);
$ca = openssl_x509_parse($caPem);
var_dump($ca['name'], $ca['extensions'], $ca['criticalExtensions'], $ca['serialNumber'], $ca['serialNumberHex']);
var_dump(openssl_x509_parse("garbage"));

foreach (['md5', 'sha1', 'sha256'] as $algo) {
    var_dump(openssl_x509_fingerprint($leaf, $algo));
}
var_dump(openssl_x509_fingerprint($leafPem));
var_dump(bin2hex(openssl_x509_fingerprint($leaf, 'sha1', true)));
var_dump(openssl_x509_fingerprint($leaf, 'nope'));
var_dump(openssl_x509_fingerprint("garbage"));

var_dump(openssl_x509_export($leaf, $out), $out === $leafPem);
var_dump(openssl_x509_export("garbage", $out2), isset($out2));
$file = sys_get_temp_dir() . '/zphp_openssl_x509_' . getmypid() . '.pem';
var_dump(openssl_x509_export_to_file($leaf, $file));
var_dump(openssl_x509_parse(file_get_contents($file)) === $parsed);
unlink($file);
var_dump(openssl_x509_export_to_file($leaf, "$dir/no/such/dir/out.pem"));

$leafKey = file_get_contents("$dir/leaf.key");
$caKey = file_get_contents("$dir/ca.key");
var_dump(openssl_x509_check_private_key($leaf, $leafKey));
var_dump(openssl_x509_check_private_key($leaf, $caKey));
var_dump(openssl_x509_check_private_key($leaf, "garbage"));
var_dump(openssl_x509_check_private_key("garbage", $leafKey));

var_dump(openssl_x509_verify($leaf, $caPem));
var_dump(openssl_x509_verify($leaf, openssl_pkey_get_public($leafPem)));
var_dump(openssl_x509_verify($caPem, $caPem));
var_dump(openssl_x509_verify("garbage", $caPem));
var_dump(openssl_x509_verify($leaf, "garbage"));

foreach ([X509_PURPOSE_SSL_CLIENT, X509_PURPOSE_SSL_SERVER, X509_PURPOSE_SMIME_SIGN, X509_PURPOSE_SMIME_ENCRYPT, X509_PURPOSE_ANY, X509_PURPOSE_CRL_SIGN] as $purpose) {
    var_dump(openssl_x509_checkpurpose($leaf, $purpose, ["$dir/ca.pem"]));
}
var_dump(openssl_x509_checkpurpose($leaf, X509_PURPOSE_SSL_CLIENT, [$dir]));
var_dump(openssl_x509_checkpurpose($leaf, X509_PURPOSE_SSL_CLIENT, [], "$dir/ca.pem"));
var_dump(openssl_x509_checkpurpose($caPem, X509_PURPOSE_CRL_SIGN, ["$dir/ca.pem"]));
var_dump(openssl_x509_checkpurpose($leaf, X509_PURPOSE_SSL_CLIENT, ["$dir/missing.pem"]));
var_dump(openssl_x509_checkpurpose($leaf, X509_PURPOSE_SSL_CLIENT, [], "$dir/missing.pem"));
var_dump(openssl_x509_checkpurpose($leaf, X509_PURPOSE_SSL_CLIENT, [], "$dir/leaf.key"));
var_dump(openssl_x509_checkpurpose("garbage", X509_PURPOSE_SSL_CLIENT));

foreach ([fn() => openssl_x509_parse([]), fn() => openssl_x509_read(new stdClass), fn() => openssl_x509_free("x"), fn() => openssl_x509_checkpurpose($leaf, X509_PURPOSE_ANY, ["a\0b"]), fn() => openssl_x509_read("file://a\0b")] as $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}
var_dump(@openssl_x509_free($leaf));
$k1 = openssl_x509_read($leafPem);
$k2 = openssl_x509_read($leafPem);
var_dump($k1 == $k2, $k1 == $k1);
