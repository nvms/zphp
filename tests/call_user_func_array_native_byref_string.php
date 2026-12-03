<?php
// a native writing a new string into a by-reference argument it was given
// through call_user_func_array
var_dump(call_user_func_array("is_callable", ["strlen", false, &$name]), $name);

$name = "before";
$copy = $name;
var_dump(call_user_func_array("is_callable", [[new ArrayObject, "count"], false, &$name]), $name, $copy);

$key = file_get_contents(__DIR__ . '/fixtures/openssl/rsa1024.pem');
$args = [$key, &$out];
var_dump(call_user_func_array("openssl_pkey_export", $args));
var_dump(str_starts_with($out, "-----BEGIN PRIVATE KEY-----"));

$fn = "is_callable";
for ($i = 0; $i < 3; $i++) {
    $args = ["str" . "len", false, &$n];
    call_user_func_array($fn, $args);
    echo $n, "\n";
}
