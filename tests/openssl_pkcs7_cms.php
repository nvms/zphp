<?php
// openssl_pkcs7_* and openssl_cms_*: signing and verifying, encrypting and
// decrypting S/MIME, DER and PEM messages in files, and reading the
// certificates a signature carries. nothing printed depends on a signature,
// a random key or the time
$dir = __DIR__ . '/fixtures/openssl';
$tmp = sys_get_temp_dir() . '/zphp_openssl_smime_' . getmypid();
@mkdir($tmp);
$leafPem = file_get_contents("$dir/leaf.pem");
$leafKey = file_get_contents("$dir/leaf.key");
$caPem = file_get_contents("$dir/ca.pem");
$caKey = file_get_contents("$dir/ca.key");
file_put_contents("$tmp/plain.txt", "Content-Type: text/plain\r\n\r\nhello from zphp\r\n");
$headers = ['To' => 'someone@example.test', 'Subject' => 'a test', 'X-Plain-Header'];

function ours(string $file): array {
    // the lines a header array put first
    return array_slice(explode("\n", file_get_contents($file)), 0, 3);
}

// pkcs7
var_dump(openssl_pkcs7_sign("$tmp/plain.txt", "$tmp/signed.eml", $leafPem, $leafKey, $headers));
var_dump(ours("$tmp/signed.eml"));
var_dump(openssl_pkcs7_verify("$tmp/signed.eml", 0, "$tmp/signers.pem", ["$dir/ca.pem"], null, "$tmp/content.txt", "$tmp/p7.pem"));
var_dump(file_get_contents("$tmp/signers.pem") === $leafPem, file_get_contents("$tmp/content.txt"));
var_dump(openssl_pkcs7_read(file_get_contents("$tmp/p7.pem"), $certs), $certs === [$leafPem]);
var_dump(openssl_pkcs7_verify("$tmp/signed.eml", 0));
var_dump(openssl_pkcs7_verify("$tmp/signed.eml", PKCS7_NOVERIFY));
var_dump(openssl_pkcs7_verify("$tmp/signed.eml", 0, null, ["$dir/ca.pem"], "$dir/missing.pem"));
var_dump(openssl_pkcs7_verify("$tmp/plain.txt", 0, null, ["$dir/ca.pem"]));
var_dump(openssl_pkcs7_verify("$tmp/missing.eml", 0));
var_dump(openssl_pkcs7_sign("$tmp/plain.txt", "$tmp/signed2.eml", openssl_x509_read($leafPem), $leafKey, null, PKCS7_BINARY | PKCS7_NOCERTS, "$dir/ca.pem"));
var_dump(openssl_pkcs7_verify("$tmp/signed2.eml", PKCS7_NOVERIFY, null, [], "$dir/leaf.pem"));
var_dump(openssl_pkcs7_sign("$tmp/plain.txt", "$tmp/x.eml", $leafPem, $caKey, null));
var_dump(openssl_pkcs7_sign("$dir/missing.txt", "$tmp/x.eml", $leafPem, $leafKey, null));
var_dump(openssl_pkcs7_sign("$tmp/plain.txt", "$tmp/x.eml", "garbage", $leafKey, null));
var_dump(openssl_pkcs7_sign("$tmp/plain.txt", "$tmp/x.eml", $leafPem, "garbage", null));

foreach ([OPENSSL_CIPHER_AES_128_CBC, OPENSSL_CIPHER_AES_256_CBC, OPENSSL_CIPHER_3DES] as $cipher) {
    var_dump(openssl_pkcs7_encrypt("$tmp/plain.txt", "$tmp/enc.eml", $leafPem, $headers, 0, $cipher));
    var_dump(ours("$tmp/enc.eml"));
    var_dump(openssl_pkcs7_decrypt("$tmp/enc.eml", "$tmp/dec.txt", $leafPem, $leafKey));
    var_dump(file_get_contents("$tmp/dec.txt"));
}
var_dump(openssl_pkcs7_encrypt("$tmp/plain.txt", "$tmp/enc.eml", [$leafPem, openssl_x509_read($caPem)], null));
var_dump(openssl_pkcs7_decrypt("$tmp/enc.eml", "$tmp/dec.txt", $caPem, $caKey), file_get_contents("$tmp/dec.txt"));
var_dump(openssl_pkcs7_decrypt("$tmp/enc.eml", "$tmp/dec.txt", $leafPem, $caKey));
var_dump(openssl_pkcs7_decrypt("$tmp/enc.eml", "$tmp/dec.txt", [$leafPem, $leafKey]));
var_dump(openssl_pkcs7_decrypt("$tmp/plain.txt", "$tmp/dec.txt", $leafPem, $leafKey));
var_dump(openssl_pkcs7_encrypt("$tmp/plain.txt", "$tmp/enc.eml", "garbage", null));
var_dump(openssl_pkcs7_encrypt("$tmp/plain.txt", "$tmp/enc.eml", $leafPem, null, 0, 99));
var_dump(openssl_pkcs7_read("garbage", $none), isset($none));

// cms
foreach ([OPENSSL_ENCODING_SMIME, OPENSSL_ENCODING_DER, OPENSSL_ENCODING_PEM] as $encoding) {
    var_dump(openssl_cms_sign("$tmp/plain.txt", "$tmp/cms.sig", $leafPem, $leafKey, $headers, 0, $encoding));
    if ($encoding == OPENSSL_ENCODING_SMIME) var_dump(ours("$tmp/cms.sig"));
    var_dump(openssl_cms_verify("$tmp/cms.sig", 0, "$tmp/cms_signers.pem", ["$dir/ca.pem"], null, "$tmp/cms_content.txt", "$tmp/cms.p7", null, $encoding));
    var_dump(file_get_contents("$tmp/cms_signers.pem") === $leafPem, file_get_contents("$tmp/cms_content.txt"));
    var_dump(openssl_cms_read(file_get_contents("$tmp/cms.p7"), $certs), $certs === [$leafPem]);
}
// a detached signature in its own file
var_dump(openssl_cms_sign("$tmp/plain.txt", "$tmp/cms.det", $leafPem, $leafKey, null, OPENSSL_CMS_DETACHED, OPENSSL_ENCODING_PEM));
var_dump(openssl_cms_verify("$tmp/plain.txt", OPENSSL_CMS_DETACHED, null, ["$dir/ca.pem"], null, null, null, "$tmp/cms.det", OPENSSL_ENCODING_PEM));
var_dump(openssl_cms_verify("$tmp/plain.txt", OPENSSL_CMS_DETACHED, null, ["$dir/ca.pem"], null, null, null, "$tmp/cms.det", OPENSSL_ENCODING_SMIME));
var_dump(openssl_cms_sign("$tmp/plain.txt", "$tmp/cms.det", $leafPem, $leafKey, null, OPENSSL_CMS_DETACHED));
var_dump(openssl_cms_sign("$tmp/plain.txt", "$tmp/cms.x", $leafPem, $leafKey, null, 0, 7));
var_dump(openssl_cms_verify("$tmp/cms.sig", 0, null, [], null, null, null, null, 7));
var_dump(openssl_cms_verify("$tmp/plain.txt", OPENSSL_CMS_NOVERIFY));

foreach ([OPENSSL_ENCODING_SMIME, OPENSSL_ENCODING_DER, OPENSSL_ENCODING_PEM] as $encoding) {
    var_dump(openssl_cms_encrypt("$tmp/plain.txt", "$tmp/cms.enc", [$leafPem], $headers, 0, $encoding));
    if ($encoding == OPENSSL_ENCODING_SMIME) var_dump(ours("$tmp/cms.enc"));
    var_dump(openssl_cms_decrypt("$tmp/cms.enc", "$tmp/cms.dec", $leafPem, $leafKey, $encoding));
    var_dump(file_get_contents("$tmp/cms.dec"));
}
var_dump(openssl_cms_encrypt("$tmp/plain.txt", "$tmp/cms.enc", $leafPem, null, 0, OPENSSL_ENCODING_PEM, "aes-256-gcm"));
var_dump(openssl_cms_decrypt("$tmp/cms.enc", "$tmp/cms.dec", $leafPem, $leafKey, OPENSSL_ENCODING_PEM), file_get_contents("$tmp/cms.dec"));
var_dump(openssl_cms_encrypt("$tmp/plain.txt", "$tmp/cms.enc", $leafPem, null, 0, OPENSSL_ENCODING_SMIME, "nope"));
var_dump(openssl_cms_encrypt("$tmp/plain.txt", "$tmp/cms.enc", $leafPem, null, 0, 7));
var_dump(openssl_cms_decrypt("$tmp/plain.txt", "$tmp/cms.dec", $leafPem, $leafKey));
var_dump(openssl_cms_read("garbage", $none));

foreach ([
    fn() => openssl_cms_verify("$tmp/cms.sig"),
    fn() => openssl_cms_decrypt("$tmp/cms.enc", "$tmp/cms.dec", $leafPem, $leafKey, 7),
    fn() => openssl_pkcs7_verify("$tmp/signed.eml", 0, null, [], null, "a\0b"),
    fn() => openssl_pkcs7_encrypt("$tmp/plain.txt", "$tmp/enc.eml", ["file://a\0b"], null),
    fn() => openssl_cms_encrypt("$tmp/plain.txt", "$tmp/cms.enc", $leafPem, null, 0, 0, []),
    fn() => openssl_pkcs7_sign("$tmp/plain.txt", "$tmp/x.eml", $leafPem, $leafKey, "headers"),
] as $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}
array_map('unlink', glob("$tmp/*"));
rmdir($tmp);
