<?php
// ext/openssl's module: the error queue openssl_error_string() reads,
// options read from an openssl.cnf, and the paths its functions accept
$dir = __DIR__ . '/fixtures/openssl';
$cnf = "$dir/test.cnf";
$key = openssl_pkey_get_private(file_get_contents("$dir/rsa1024.pem"));

// the system library's own errors vary with the openssl build (its
// config and random seed file lookups), so they are left out
function drain() {
    while (($e = openssl_error_string()) !== false) {
        if (!str_contains($e, "system library")) echo "  ", $e, "\n";
    }
}

echo "queue\n";
var_dump(openssl_error_string());
openssl_pkey_get_private("junk");
drain();
// the ring keeps the newest fifteen
for ($i = 0; $i < 20; $i++) {
    openssl_pkey_get_public("junk");
}
$n = 0;
while (openssl_error_string() !== false) $n++;
var_dump($n);
openssl_pkey_get_public("file://$dir/missing.pem");
drain();

echo "config\n";
var_dump(openssl_pkey_export($key, $out, "pw", ['config' => $cnf]), str_contains($out, "ENCRYPTED"));
var_dump(openssl_pkey_export($key, $out, "pw", ['config' => $cnf, 'encrypt_key' => true]), str_contains($out, "ENCRYPTED"));
var_dump(openssl_pkey_export($key, $out, "pw", ['config' => $cnf, 'encrypt_key' => true, 'encrypt_key_cipher' => OPENSSL_CIPHER_AES_256_CBC]), str_contains($out, "ENCRYPTED"));
var_dump(openssl_pkey_get_details(openssl_pkey_get_private($out, "pw"))['bits']);
var_dump(openssl_pkey_export($key, $out, "pw", ['config' => $cnf, 'encrypt_key' => true, 'encrypt_key_cipher' => 99]));
while (openssl_error_string() !== false);
var_dump(openssl_pkey_export($key, $out, null, ['config' => "$dir/missing.cnf"]));
// the config load's failure waits in openssl's queue for the next read;
// whether the default config loaded too depends on the build
$seen = false;
while (($e = openssl_error_string()) !== false) {
    if (str_contains($e, "configuration file routines::no such file")) $seen = true;
}
var_dump($seen);
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf, 'config_section_name' => 'other']));
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf, 'config_section_name' => 'badmask']));
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf, 'config_section_name' => 'badmd']));
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf, 'x509_extensions' => 'nope']));
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf, 'curve_name' => 'nope']));
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf, 'digest_alg' => 'sha512', 'curve_name' => 'prime256v1']));
var_dump(openssl_pkey_new(['config' => $cnf, 'config_section_name' => 'other', 'private_key_bits' => 128]));
var_dump(openssl_pkey_new(['config' => $cnf, 'private_key_type' => OPENSSL_KEYTYPE_DSA, 'private_key_bits' => 100]));
var_dump(openssl_pkey_new(['config' => $cnf, 'private_key_type' => -1]));
while (openssl_error_string() !== false);

echo "paths\n";
$tmp = sys_get_temp_dir() . '/zphp_openssl_module_' . getmypid() . '.pem';
var_dump(openssl_pkey_export_to_file($key, $tmp, null, ["config" => $cnf]));
var_dump(file_get_contents($tmp) === file_get_contents("$dir/rsa1024.pem"));
var_dump(openssl_pkey_get_details(openssl_pkey_get_private("file://$tmp"))['bits']);
unlink($tmp);
var_dump(openssl_pkey_export_to_file($key, "$dir/no/such/dir/x.pem", null, ["config" => $cnf]));
var_dump(openssl_pkey_export_to_file("junk", $tmp));
var_dump(openssl_pkey_export($key, $out, null, ['config' => $cnf]) && $out === file_get_contents("$dir/rsa1024.pem"));
try {
    openssl_pkey_export_to_file($key, "a\0b");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    openssl_pkey_get_public("file://\0");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
var_dump(openssl_pkey_get_public("file://"));
ini_set('open_basedir', __DIR__);
$outside = dirname(__DIR__) . DIRECTORY_SEPARATOR . "zphp-openssl-nope.pem";
var_dump(openssl_pkey_get_public("file://$outside"));
var_dump(openssl_pkey_export_to_file($key, $outside), file_exists($outside));
var_dump(openssl_pkey_get_details(openssl_pkey_get_public("file://$dir/rsa1024.pub.pem"))['bits']);

echo "locations\n";
$loc = openssl_get_cert_locations();
var_dump(array_keys($loc), $loc['default_cert_file_env'], $loc['default_cert_dir_env'], $loc['ini_cafile'], $loc['ini_capath']);
var_dump(OPENSSL_VERSION_NUMBER >= 0x30000000, str_starts_with(OPENSSL_VERSION_TEXT, "OpenSSL 3"), strlen(OPENSSL_DEFAULT_STREAM_CIPHERS));
