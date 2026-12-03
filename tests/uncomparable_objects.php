<?php
// handle objects php compares with zend_objects_not_comparable
$k1 = openssl_pkey_get_private(file_get_contents(__DIR__ . '/fixtures/openssl/rsa1024.pem'));
$k2 = openssl_pkey_get_private(file_get_contents(__DIR__ . '/fixtures/openssl/rsa1024.pem'));
$k3 = $k2;
var_dump($k1 == $k2, $k1 != $k2, $k2 == $k3, $k2 === $k3, $k1 <=> $k2, $k2 <=> $k1, $k1 < $k2, $k1 > $k2);
var_dump($k1 == 1, $k1 == "x", $k1 == null, $k1 == true, $k1 == false, $k1 == [], 1 <=> $k1, $k1 <=> 1, $k1 <=> null, null <=> $k1);
var_dump([$k1] == [$k2], [$k1] == [$k1], in_array($k2, [$k1]), in_array($k1, [$k1]));
var_dump($k1 == new stdClass, new stdClass == $k1);

$d1 = dir(__DIR__);
$d2 = dir(__DIR__);
var_dump($d1 == $d2, $d1 == $d1, $d1 <=> $d2);
$d1->close();
$d2->close();

$x1 = xml_parser_create();
$x2 = xml_parser_create();
var_dump($x1 == $x2, $x1 == $x1);

$i1 = inflate_init(ZLIB_ENCODING_DEFLATE);
$i2 = inflate_init(ZLIB_ENCODING_DEFLATE);
var_dump($i1 == $i2);

enum E { case A; case B; }
var_dump(E::A == E::B, E::A == E::A, E::A == 1);
