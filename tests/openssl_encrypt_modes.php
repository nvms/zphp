<?php
// openssl_encrypt/decrypt as php_openssl_encrypt/decrypt run them: iv
// padding and truncation, key padding, aead tags and aad, the option flags
$key = "0123456789abcdef";
$iv16 = "fedcba9876543210";

echo bin2hex(openssl_encrypt("hello world", "aes-128-cbc", $key, OPENSSL_RAW_DATA, $iv16)), "\n";
echo openssl_encrypt("hello world", "AES-128-CBC", $key, 0, $iv16), "\n";
var_dump(openssl_decrypt(openssl_encrypt("hello world", "aes-128-cbc", $key, 0, $iv16), "aes-128-cbc", $key, 0, $iv16));

// an iv of the wrong length is padded with NUL bytes or cut, with a warning
echo openssl_encrypt("data", "aes-128-cbc", $key), "\n";
echo openssl_encrypt("data", "aes-128-cbc", $key, 0, "short"), "\n";
echo openssl_encrypt("data", "aes-128-cbc", $key, 0, str_repeat("x", 20)), "\n";
var_dump(openssl_decrypt(openssl_encrypt("data", "aes-128-cbc", $key, 0, "short"), "aes-128-cbc", $key, 0, "short"));
var_dump(openssl_decrypt(openssl_encrypt("data", "aes-128-cbc", $key, 0, "short"), "aes-128-cbc", $key, 0, "short\0\0\0\0\0\0\0\0\0\0\0"));
echo openssl_encrypt("data", "aes-128-ecb", $key), "\n";

// a short key is padded with NUL bytes, a long one cut by the cipher
echo openssl_encrypt("data", "aes-256-cbc", "k", 0, $iv16), "\n";
echo openssl_encrypt("data", "aes-256-cbc", "k" . str_repeat("\0", 31), 0, $iv16), "\n";
echo openssl_encrypt("data", "aes-128-cbc", $key . "extra", 0, $iv16), "\n";
var_dump(openssl_encrypt("data", "aes-128-cbc", "k", OPENSSL_DONT_ZERO_PAD_KEY, $iv16));
echo bin2hex(openssl_encrypt("data", "bf-cbc", "k", OPENSSL_RAW_DATA | OPENSSL_DONT_ZERO_PAD_KEY, "12345678") ?: ''), "\n";

// no padding: the data must fill whole blocks
var_dump(openssl_encrypt("data", "aes-128-cbc", $key, OPENSSL_ZERO_PADDING, $iv16));
$block = str_repeat("A", 16);
$enc = openssl_encrypt($block, "aes-128-cbc", $key, OPENSSL_RAW_DATA | OPENSSL_ZERO_PADDING, $iv16);
echo bin2hex($enc), "\n";
var_dump(openssl_decrypt($enc, "aes-128-cbc", $key, OPENSSL_RAW_DATA | OPENSSL_ZERO_PADDING, $iv16));
var_dump(strlen(openssl_decrypt(openssl_encrypt($block, "aes-128-cbc", $key, OPENSSL_RAW_DATA, $iv16), "aes-128-cbc", $key, OPENSSL_RAW_DATA | OPENSSL_ZERO_PADDING, $iv16)));

// gcm: the tag goes out by reference, comes back in; aad is authenticated
$gcm_iv = "123456789012";
$c = openssl_encrypt("secret text", "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $tag, "header");
echo bin2hex($c), " ", bin2hex($tag), "\n";
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $tag, "header"));
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $tag, "other"));
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $tag));
$c = openssl_encrypt("secret text", "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $tag8, "", 8);
echo bin2hex($c), " ", bin2hex($tag8), "\n";
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $tag8));
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, substr($tag8, 0, 4)));
var_dump(openssl_encrypt("x", "aes-128-gcm", $key, 0, $gcm_iv, $big, "", 17), $big);
var_dump(openssl_encrypt("x", "aes-128-gcm", $key, 0, $gcm_iv));
var_dump(openssl_encrypt("x", "aes-128-gcm", $key, 0, "", $empty_iv_tag));
$c = openssl_encrypt("long iv", "aes-128-gcm", $key, OPENSSL_RAW_DATA, str_repeat("i", 32), $t);
echo bin2hex($c), " ", bin2hex($t), "\n";
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, str_repeat("i", 32), $t));
$c = openssl_encrypt("null aad", "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $t, null);
echo bin2hex($t), "\n";
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $t, null));
var_dump(openssl_decrypt($c, "aes-128-gcm", $key, OPENSSL_RAW_DATA, $gcm_iv, $t, ""));

// a tag argument on a cipher without one is set to null
$notag = "unchanged";
echo openssl_encrypt("x", "aes-128-cbc", $key, 0, $iv16, $notag), "\n";
var_dump($notag);
var_dump(openssl_decrypt(openssl_encrypt("x", "aes-128-cbc", $key, 0, $iv16), "aes-128-cbc", $key, 0, $iv16, "tag"));

// ccm runs once over the whole message
$c = openssl_encrypt("ccm data", "aes-128-ccm", $key, OPENSSL_RAW_DATA, "1234567", $ccm_tag, "aad", 12);
echo bin2hex($c), " ", bin2hex($ccm_tag), "\n";
var_dump(openssl_decrypt($c, "aes-128-ccm", $key, OPENSSL_RAW_DATA, "1234567", $ccm_tag, "aad"));
var_dump(openssl_decrypt($c, "aes-128-ccm", $key, OPENSSL_RAW_DATA, "1234567", $ccm_tag, "bad"));

// ocb takes the tag length when decrypting too
$c = openssl_encrypt("ocb data", "aes-128-ocb", $key, OPENSSL_RAW_DATA, "123456789012", $ocb_tag, "", 12);
echo bin2hex($c), " ", bin2hex($ocb_tag), "\n";
var_dump(openssl_decrypt($c, "aes-128-ocb", $key, OPENSSL_RAW_DATA, "123456789012", $ocb_tag));

// chacha20-poly1305
$k32 = str_repeat("K", 32);
$c = openssl_encrypt("chacha", "chacha20-poly1305", $k32, OPENSSL_RAW_DATA, "123456789012", $cc_tag, "aad");
echo bin2hex($c), " ", bin2hex($cc_tag), "\n";
var_dump(openssl_decrypt($c, "chacha20-poly1305", $k32, OPENSSL_RAW_DATA, "123456789012", $cc_tag, "aad"));

// stream modes and empty input
echo bin2hex(openssl_encrypt("", "aes-128-ctr", $key, OPENSSL_RAW_DATA, $iv16)), "|\n";
var_dump(openssl_encrypt("", "aes-128-ctr", $key, 0, $iv16));
echo openssl_encrypt("", "aes-128-cbc", $key, 0, $iv16), "\n";
var_dump(openssl_decrypt("", "aes-128-cbc", $key, 0, $iv16));

// decrypt failures and base64 handling
var_dump(openssl_decrypt("not base64 !!", "aes-128-cbc", $key, 0, $iv16));
var_dump(openssl_decrypt("garbage", "aes-128-cbc", $key, OPENSSL_RAW_DATA, $iv16));
$b64 = openssl_encrypt("spaced", "aes-128-cbc", $key, 0, $iv16);
var_dump(openssl_decrypt(chunk_split($b64, 4, "\n"), "aes-128-cbc", $key, 0, $iv16));

// unknown ciphers and empty names
var_dump(openssl_encrypt("x", "nope", $key));
var_dump(openssl_decrypt("x", "nope", $key));
var_dump(openssl_cipher_iv_length("nope"), openssl_cipher_key_length("nope"));
var_dump(openssl_cipher_iv_length("AES-128-GCM"), openssl_cipher_key_length("aes-256-xts"), openssl_cipher_iv_length("aes-128-ecb"));
foreach (['openssl_cipher_iv_length', 'openssl_cipher_key_length'] as $f) {
    try {
        $f("");
    } catch (ValueError $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}
try {
    openssl_decrypt("x", "", $key);
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
var_dump(openssl_encrypt("x", "", $key));

// digests
echo openssl_digest("abc", "sha256"), "\n";
echo bin2hex(openssl_digest("abc", "SHA512", true)), "\n";
echo openssl_digest("abc", "md5"), " ", openssl_digest("", "sha3-256"), "\n";
var_dump(openssl_digest("abc", "nope"));
echo bin2hex(openssl_pbkdf2("password", "salt", 20, 2)), "\n";
var_dump(openssl_pbkdf2("p", "s", 4, 1, "nope"));
try {
    openssl_pbkdf2("p", "s", 0, 1);
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    openssl_random_pseudo_bytes(-1);
} catch (ValueError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
var_dump(strlen(openssl_random_pseudo_bytes(7, $strong)), $strong);
