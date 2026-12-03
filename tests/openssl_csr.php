<?php
// openssl_csr_*: requests from a dn, a config's defaults, attributes and
// extension sections, signed into certificates; read back field by field
$dir = __DIR__ . '/fixtures/openssl';
$config = ['config' => "$dir/req.cnf"];
$leafKey = openssl_pkey_get_private(file_get_contents("$dir/leaf.key"));
$caKey = file_get_contents("$dir/ca.key");
$caPem = file_get_contents("$dir/ca.pem");

$dn = [
    'commonName' => 'csr.example.test',
    'organizationalUnitName' => ['first unit', 'second unit'],
    'emailAddress' => 'csr@example.test',
    'notAField' => 'ignored',
    5 => 'numeric keys are skipped',
];
$key = $leafKey;
$csr = openssl_csr_new($dn, $key, $config + ['req_extensions' => 'v3_req'], ['challengePassword' => 'secret', 'bogusAttribute' => 'x', 7 => 'y']);
var_dump($csr);
var_dump(openssl_csr_get_subject($csr));
var_dump(openssl_csr_get_subject($csr, false));
$pub = openssl_csr_get_public_key($csr);
var_dump($pub);
var_dump(openssl_pkey_get_details($pub)['key'] === openssl_pkey_get_details($leafKey)['key']);

var_dump(openssl_csr_export($csr, $pem));
var_dump(substr($pem, 0, 35));
var_dump(openssl_csr_get_subject($pem) === openssl_csr_get_subject($csr));
var_dump(openssl_csr_export($csr, $text, false), str_contains($text, 'Certificate Request:'), str_contains($text, 'challengePassword'));
$file = sys_get_temp_dir() . '/zphp_openssl_csr_' . getmypid() . '.pem';
var_dump(openssl_csr_export_to_file($csr, $file));
var_dump(openssl_csr_get_subject("file://$file") === openssl_csr_get_subject($csr));
unlink($file);
var_dump(openssl_csr_export_to_file($csr, "$dir/no/such/dir/out.pem"));

// self-signed, then signed by the fixture ca with a serial and extensions
$self = openssl_csr_sign($csr, null, $leafKey, 30, $config, 42);
$parsed = openssl_x509_parse($self);
var_dump($parsed['subject'], $parsed['issuer'], $parsed['serialNumber'], $parsed['version'], $parsed['validTo_time_t'] - $parsed['validFrom_time_t']);
var_dump(openssl_x509_verify($self, $pub));
$signed = openssl_csr_sign($pem, $caPem, $caKey, 365, $config + ['x509_extensions' => 'v3_leaf', 'digest_alg' => 'sha384'], 0, 'DEADBEEF01');
$parsed = openssl_x509_parse($signed);
var_dump($parsed['issuer'], $parsed['serialNumberHex'], $parsed['signatureTypeSN'], $parsed['extensions']['subjectAltName'], $parsed['extensions']['keyUsage']);
var_dump(openssl_x509_verify($signed, $caPem));
var_dump(openssl_x509_checkpurpose($signed, X509_PURPOSE_SMIME_SIGN, ["$dir/ca.pem"]));
var_dump(openssl_csr_sign($csr, $caPem, $leafKey, 1, $config));
var_dump(openssl_csr_sign($csr, null, $leafKey, -1, $config));
var_dump(openssl_csr_sign($csr, null, $leafKey, 1, $config, 0, str_repeat('A', 201)));
var_dump(openssl_csr_sign($csr, null, $leafKey, 1, $config, 0, 'zz'));
var_dump(openssl_csr_sign($csr, null, $leafKey, 1, $config + ['x509_extensions' => 'broken_ext']));
var_dump(openssl_csr_sign("garbage", null, $leafKey, 1, $config));
var_dump(openssl_csr_sign($csr, "garbage", $leafKey, 1, $config));
var_dump(openssl_csr_sign($csr, null, "garbage", 1, $config));

// the config's defaults alone, and a key the function makes
$key = null;
$defaults = openssl_csr_new([], $key, $config + ['private_key_bits' => 1024]);
var_dump(openssl_csr_get_subject($defaults));
var_dump($key instanceof OpenSSLAsymmetricKey, openssl_pkey_get_details($key)['bits']);
$ec = null;
$ecCsr = openssl_csr_new(['commonName' => 'ec'], $ec, $config + ['private_key_type' => OPENSSL_KEYTYPE_EC, 'curve_name' => 'prime256v1']);
var_dump(openssl_pkey_get_details($ec)['ec']['curve_name'], openssl_pkey_get_details(openssl_csr_get_public_key($ecCsr))['type'] === OPENSSL_KEYTYPE_EC);

var_dump(openssl_csr_new(['commonName' => 'x'], $leafKey, $config + ['req_extensions' => 'missing_section']));
var_dump(openssl_csr_new(['countryName' => 'too long'], $leafKey, $config));
var_dump(openssl_csr_get_subject("garbage"), openssl_csr_get_public_key("garbage"));
var_dump(openssl_csr_export("garbage", $nothing), openssl_csr_export_to_file("garbage", $file));

foreach ([fn() => openssl_csr_new("dn", $key), fn() => openssl_csr_get_subject([]), fn() => openssl_csr_sign($csr, null, $leafKey, 1, null, 0, "a\0b"), fn() => openssl_csr_get_public_key("file://a\0b")] as $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}
