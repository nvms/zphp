<?php
// keys from pem strings, file:// paths, [key, passphrase] arrays and
// certificates; their details, export, and the asymmetric operations
$dir = __DIR__ . '/fixtures/openssl';
$priv_pem = file_get_contents("$dir/rsa1024.pem");
$pub_pem = file_get_contents("$dir/rsa1024.pub.pem");
// a config of its own: the system's may be missing (key generation and
// export fail without one)
$cfg = ['config' => "$dir/openssl.cnf"];

var_dump(class_exists('OpenSSLAsymmetricKey'), class_exists('OpenSSLCertificateSigningRequest'));
var_dump(OPENSSL_KEYTYPE_RSA, OPENSSL_KEYTYPE_DSA, OPENSSL_KEYTYPE_DH, OPENSSL_KEYTYPE_EC, OPENSSL_KEYTYPE_X25519, OPENSSL_KEYTYPE_ED25519, OPENSSL_KEYTYPE_X448, OPENSSL_KEYTYPE_ED448);
var_dump(OPENSSL_PKCS1_PADDING, OPENSSL_NO_PADDING, OPENSSL_PKCS1_OAEP_PADDING, OPENSSL_PKCS1_PSS_PADDING, OPENSSL_RSA_PSS_SALTLEN_DIGEST, OPENSSL_RSA_PSS_SALTLEN_AUTO, OPENSSL_RSA_PSS_SALTLEN_MAX);
var_dump(OPENSSL_ALGO_SHA1, OPENSSL_ALGO_MD5, OPENSSL_ALGO_MD4, OPENSSL_ALGO_SHA224, OPENSSL_ALGO_SHA256, OPENSSL_ALGO_SHA384, OPENSSL_ALGO_SHA512, OPENSSL_ALGO_RMD160);
var_dump(OPENSSL_CIPHER_AES_128_CBC, OPENSSL_CIPHER_3DES, OPENSSL_ENCODING_PEM, PKCS7_DETACHED, PKCS7_BINARY, OPENSSL_CMS_BINARY, X509_PURPOSE_ANY, X509_PURPOSE_SSL_SERVER);

$priv = openssl_pkey_get_private($priv_pem);
var_dump($priv);
$from_file = openssl_pkey_get_private("file://$dir/rsa1024.pem");
var_dump($from_file instanceof OpenSSLAsymmetricKey);
var_dump(openssl_get_privatekey($priv_pem) instanceof OpenSSLAsymmetricKey);

$d = openssl_pkey_get_details($priv);
var_dump($d['bits'], $d['type'], array_keys($d), array_keys($d['rsa']), bin2hex($d['rsa']['e']));
var_dump($d['key'] === $pub_pem);
var_dump(bin2hex($d['rsa']['n']) === bin2hex(openssl_pkey_get_details(openssl_pkey_get_public($pub_pem))['rsa']['n']));

$pub = openssl_pkey_get_public($pub_pem);
var_dump(array_keys(openssl_pkey_get_details($pub)['rsa']));
$cert_key = openssl_pkey_get_public(file_get_contents("$dir/rsa1024_cert.pem"));
var_dump(openssl_pkey_get_details($cert_key)['key'] === $pub_pem);
var_dump(openssl_pkey_get_details(openssl_get_publickey("file://$dir/rsa1024_cert.pem"))['bits']);

// export: unencrypted pkcs#8 is the same pem back
var_dump(openssl_pkey_export($priv, $out, null, $cfg), $out === $priv_pem);
var_dump(openssl_pkey_export($priv, $enc_out, "secret", $cfg), str_contains($enc_out, "ENCRYPTED PRIVATE KEY"));
var_dump(openssl_pkey_get_details(openssl_pkey_get_private($enc_out, "secret"))['key'] === $pub_pem);
var_dump(openssl_pkey_get_private($enc_out, "wrong"));
var_dump(openssl_pkey_get_private($enc_out));
var_dump(openssl_pkey_get_private([$enc_out, "secret"]) instanceof OpenSSLAsymmetricKey);
var_dump(openssl_pkey_get_private(["file://$dir/rsa1024_pass_php.pem", "php"]) instanceof OpenSSLAsymmetricKey);
var_dump(openssl_pkey_get_private([1 => "php", 0 => "file://$dir/rsa1024_pass_php.pem"]) instanceof OpenSSLAsymmetricKey);
var_dump(openssl_pkey_get_private(["file://$dir/rsa1024_pass_php.pem", 123]));
var_dump(openssl_pkey_export($priv, $no_cipher, "secret", ['encrypt_key' => false] + $cfg), $no_cipher === $priv_pem);

// keys that are not keys
var_dump(openssl_pkey_get_private("not a key"));
var_dump(openssl_pkey_get_public("not a key"));
var_dump(openssl_pkey_get_private(123));
var_dump(openssl_pkey_get_private($pub));
var_dump(openssl_pkey_get_public($priv));
var_dump(openssl_pkey_get_public("file://$dir/missing.pem"));
try {
    openssl_pkey_get_private([$priv_pem]);
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    openssl_pkey_get_private("file://$dir/a\0b.pem");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    openssl_pkey_get_details("x");
} catch (TypeError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    new OpenSSLAsymmetricKey();
} catch (Error $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    clone $priv;
} catch (Error $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}

// signatures: rsa pkcs#1 v1.5 and ed25519 are deterministic
var_dump(openssl_sign("hello", $sig, $priv), bin2hex($sig));
var_dump(openssl_sign("hello", $sig256, $priv_pem, OPENSSL_ALGO_SHA256), bin2hex($sig256));
var_dump(openssl_sign("hello", $sig512, $priv, "sha512"), strlen($sig512));
var_dump(openssl_verify("hello", $sig, $pub), openssl_verify("hellx", $sig, $pub));
var_dump(openssl_verify("hello", $sig256, $pub_pem, "SHA256"), openssl_verify("hello", $sig256, $pub, OPENSSL_ALGO_SHA1));
var_dump(openssl_verify("hello", $sig512, "file://$dir/rsa1024_cert.pem", OPENSSL_ALGO_SHA512));
var_dump(openssl_sign("hello", $pss, $priv, "sha256", OPENSSL_PKCS1_PSS_PADDING), strlen($pss));
var_dump(openssl_verify("hello", $pss, $pub, "sha256", OPENSSL_PKCS1_PSS_PADDING));
var_dump(openssl_verify("hello", $pss, $pub, "sha256"));
var_dump(openssl_sign("hello", $pss2, $priv, "sha256", OPENSSL_PKCS1_PSS_PADDING, 10), openssl_verify("hello", $pss2, $pub, "sha256", OPENSSL_PKCS1_PSS_PADDING, 10));
var_dump(openssl_sign("hello", $x, $priv, "nope"));
var_dump(openssl_sign("hello", $x, $priv, 99));
var_dump(openssl_verify("hello", $sig, $pub, "nope"));
var_dump(openssl_sign("hello", $x, $priv, "sha256", 12345));
var_dump(openssl_sign("hello", $x, $pub));
var_dump(openssl_verify("hello", $sig, "junk"));
$ed = openssl_pkey_get_private(file_get_contents("$dir/ed25519.pem"));
var_dump(openssl_pkey_get_details($ed)['type'], array_keys(openssl_pkey_get_details($ed)), strlen(openssl_pkey_get_details($ed)['ed25519']['pub_key']));
var_dump(openssl_sign("msg", $edsig, $ed, 0), bin2hex($edsig));
var_dump(openssl_verify("msg", $edsig, openssl_pkey_get_public(openssl_pkey_get_details($ed)['key']), 0));
var_dump(openssl_sign("msg", $edsig, $ed, 0, OPENSSL_PKCS1_PSS_PADDING));

// rsa encryption round trips
var_dump(openssl_public_encrypt("secret", $enc, $pub), strlen($enc));
var_dump(openssl_private_decrypt($enc, $dec, $priv), $dec);
var_dump(openssl_public_encrypt("secret", $enc, $pub, OPENSSL_PKCS1_OAEP_PADDING), openssl_private_decrypt($enc, $dec, $priv, OPENSSL_PKCS1_OAEP_PADDING), $dec);
var_dump(openssl_public_encrypt("secret", $enc, $pub, OPENSSL_PKCS1_OAEP_PADDING, "sha256"), openssl_private_decrypt($enc, $dec, $priv, OPENSSL_PKCS1_OAEP_PADDING, "sha256"), $dec);
var_dump(openssl_private_decrypt($enc, $dec, $priv, OPENSSL_PKCS1_OAEP_PADDING, "sha1"));
var_dump(openssl_public_encrypt("secret", $enc, $pub, OPENSSL_PKCS1_OAEP_PADDING, "nope"));
var_dump(openssl_private_encrypt("signed", $penc, $priv), bin2hex($penc));
var_dump(openssl_public_decrypt($penc, $pdec, $pub), $pdec);
var_dump(openssl_public_decrypt($penc, $pdec, $cert_key), $pdec);
var_dump(openssl_private_encrypt("x", $none, "junk"));
var_dump(openssl_public_encrypt("x", $none, "junk"));
var_dump(openssl_private_decrypt("x", $none, $priv));
try {
    openssl_private_decrypt("x", $none, $priv, OPENSSL_PKCS1_PADDING, "sha\0256");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}

// envelopes
var_dump(openssl_seal("sealed data", $sealed, $ekeys, [$pub, $pub_pem], "aes-256-cbc", $iv), count($ekeys), strlen($ekeys[0]), strlen($iv));
var_dump(openssl_open($sealed, $opened, $ekeys[1], $priv, "aes-256-cbc", $iv), $opened);
var_dump(openssl_open($sealed, $opened, $ekeys[0], $priv_pem, "AES-256-CBC", "short"));
var_dump(openssl_seal("x", $s, $e, [$pub], "nope"));
var_dump(openssl_seal("x", $s, $e, ["junk"], "aes-128-cbc", $iv));
try {
    openssl_seal("x", $s, $e, [], "aes-128-cbc");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    openssl_seal("x", $s, $e, [$pub], "aes-128-cbc");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    openssl_open($sealed, $o, $ekeys[0], $priv, "aes-128-cbc");
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
var_dump(openssl_seal("ecb data", $sealed, $ekeys, [$pub], "aes-128-ecb"), openssl_open($sealed, $o, $ekeys[0], $priv, "aes-128-ecb"), $o);

// elliptic curves and key agreement
$ec = openssl_pkey_get_private(file_get_contents("$dir/ec_p256.pem"));
$ecd = openssl_pkey_get_details($ec);
var_dump($ecd['bits'], $ecd['type'], array_keys($ecd['ec']), $ecd['ec']['curve_name'], $ecd['ec']['curve_oid']);
$ec2 = openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_EC, 'curve_name' => 'prime256v1'] + $cfg);
$s1 = openssl_pkey_derive($ecd['key'], $ec2);
$s2 = openssl_pkey_derive(openssl_pkey_get_details($ec2)['key'], $ec);
var_dump(strlen($s1), $s1 === $s2);
var_dump(openssl_pkey_derive($pub, $priv));
var_dump(in_array('prime256v1', openssl_get_curve_names()), in_array('secp384r1', openssl_get_curve_names()));
$from_parts = openssl_pkey_new(['ec' => ['curve_name' => 'prime256v1', 'd' => $ecd['ec']['d']]]);
var_dump(openssl_pkey_get_details($from_parts)['key'] === $ecd['key']);
$pub_only = openssl_pkey_new(['ec' => ['curve_name' => 'prime256v1', 'x' => $ecd['ec']['x'], 'y' => $ecd['ec']['y']]]);
var_dump(openssl_pkey_get_details($pub_only)['key'] === $ecd['key'], isset(openssl_pkey_get_details($pub_only)['ec']['d']));
var_dump(openssl_pkey_new(['ec' => ['curve_name' => 'nope']]));
var_dump(openssl_pkey_new(['ec' => []]));
var_dump(openssl_pkey_new(['ec' => ['p' => 'x']]));
var_dump(openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_EC] + $cfg));
var_dump(openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_EC, 'curve_name' => 'nope'] + $cfg));

// keys from parts and fresh keys
$rsa = openssl_pkey_new(['rsa' => ['n' => $d['rsa']['n'], 'e' => $d['rsa']['e'], 'd' => $d['rsa']['d'], 'p' => $d['rsa']['p'], 'q' => $d['rsa']['q'], 'dmp1' => $d['rsa']['dmp1'], 'dmq1' => $d['rsa']['dmq1'], 'iqmp' => $d['rsa']['iqmp']]]);
var_dump(openssl_pkey_export($rsa, $rsa_out, null, $cfg), $rsa_out === $priv_pem);
var_dump(openssl_pkey_new(['rsa' => ['n' => 'x']]));
$x25519 = openssl_pkey_new(['x25519' => []]);
$x25519d = openssl_pkey_get_details($x25519);
var_dump($x25519d['type'], strlen($x25519d['x25519']['priv_key']), strlen($x25519d['x25519']['pub_key']));
$x25519b = openssl_pkey_new(['x25519' => ['priv_key' => $x25519d['x25519']['priv_key']]]);
var_dump(openssl_pkey_get_details($x25519b)['x25519']['pub_key'] === $x25519d['x25519']['pub_key']);
$x25519pub = openssl_pkey_new(['x25519' => ['pub_key' => $x25519d['x25519']['pub_key']]]);
var_dump(array_keys(openssl_pkey_get_details($x25519pub)['x25519']));
var_dump(strlen(openssl_pkey_derive($x25519pub, openssl_pkey_new(['x25519' => []]))));
$ed448 = openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_ED448] + $cfg);
var_dump(openssl_pkey_get_details($ed448)['type'], openssl_pkey_get_details($ed448)['bits']);
var_dump(openssl_pkey_get_details(openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_RSA, 'private_key_bits' => 512] + $cfg))['bits']);
var_dump(openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_RSA, 'private_key_bits' => 256] + $cfg));
var_dump(openssl_pkey_new(['private_key_type' => 42] + $cfg));
var_dump(openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_RSA, 'private_key_bits' => 512, 'encrypt_key_cipher' => 99] + $cfg));
var_dump(openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_RSA, 'private_key_bits' => 512, 'config' => "$dir/missing.cnf"] + $cfg));
try {
    openssl_pkey_new("x");
} catch (TypeError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}

// diffie-hellman
$dh = openssl_pkey_new(['dh' => [
    'p' => hex2bin('ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7edee386bfb5a899fa5ae9f24117c4b1fe649286651ece65381ffffffffffffffff'),
    'g' => "\x02",
]]);
$dhd = openssl_pkey_get_details($dh);
var_dump($dhd['type'], $dhd['bits'], array_keys($dhd['dh']));
$dh2 = openssl_pkey_new(['dh' => ['p' => $dhd['dh']['p'], 'g' => $dhd['dh']['g']]]);
$k1 = openssl_dh_compute_key(openssl_pkey_get_details($dh2)['dh']['pub_key'], $dh);
$k2 = openssl_dh_compute_key($dhd['dh']['pub_key'], $dh2);
var_dump(strlen($k1), $k1 === $k2, $k1 === openssl_pkey_derive(openssl_pkey_get_details($dh2)['key'], $dh));
$dh3 = openssl_pkey_new(['dh' => ['p' => $dhd['dh']['p'], 'g' => $dhd['dh']['g'], 'priv_key' => $dhd['dh']['priv_key']]]);
var_dump(openssl_pkey_get_details($dh3)['dh']['pub_key'] === $dhd['dh']['pub_key']);
var_dump(openssl_dh_compute_key("x", $priv));

// openssl_pkey_free is a no-op kept for compatibility
var_dump(openssl_pkey_free($priv), $priv instanceof OpenSSLAsymmetricKey);
