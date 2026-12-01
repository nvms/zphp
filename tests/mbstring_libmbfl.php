<?php
// mbstring's encodings and functions as php's libmbfl gives them: conversion
// to and from every text encoding, error markers, detection, case mapping,
// widths, kana and numeric entities

$text = "日本語テキスト ｶﾀｶﾅ Ünïcödé €100 😀";
$encodings = [
    'UTF-8', 'UTF-16', 'UTF-16LE', 'UTF-16BE', 'UTF-32', 'UCS-2', 'UCS-4LE', 'UTF-7', 'UTF7-IMAP',
    'ASCII', 'ISO-8859-1', 'ISO-8859-2', 'ISO-8859-7', 'ISO-8859-15', 'Windows-1252', 'Windows-1251',
    'KOI8-R', 'CP866', 'ArmSCII-8', 'CP850', 'SJIS', 'SJIS-win', 'CP932', 'SJIS-mac', 'SJIS-2004',
    'EUC-JP', 'eucJP-win', 'CP51932', 'EUC-JP-2004', 'JIS', 'ISO-2022-JP', 'ISO-2022-JP-MS',
    'ISO-2022-JP-2004', 'CP50220', 'CP50221', 'CP50222', 'EUC-CN', 'CP936', 'GB18030', 'HZ',
    'EUC-TW', 'BIG-5', 'CP950', 'EUC-KR', 'UHC', 'ISO-2022-KR', 'SJIS-Mobile#DOCOMO',
    'UTF-8-Mobile#KDDI-B', 'HTML-ENTITIES',
];
foreach ($encodings as $enc) {
    $out = @mb_convert_encoding($text, $enc, 'UTF-8');
    $back = @mb_convert_encoding($out, 'UTF-8', $enc);
    echo str_pad($enc, 22), bin2hex($out), "\n", str_pad('', 22), $back, "\n";
    echo str_pad('', 22), mb_strlen($out, $enc), ' ', mb_strwidth($out, $enc), ' ', var_export(mb_check_encoding($out, $enc), true), "\n";
}

// invalid input and the substitute character
$bad = "a\xff\xfeb\xc3\x28c\xe2\x82";
foreach ([63, 0x3013, 'none', 'long', 'entity'] as $sub) {
    mb_substitute_character($sub);
    echo var_export($sub, true), ': ', bin2hex(mb_convert_encoding($bad, 'UTF-8', 'UTF-8')), ' ', mb_convert_encoding("\x81\x20\x82\xa0", 'UTF-8', 'SJIS'), ' ', mb_convert_encoding("€Ω", 'ISO-8859-1', 'UTF-8'), "\n";
}
mb_substitute_character(63);
var_dump(mb_scrub($bad), mb_strlen($bad), mb_substr($bad, 1, 3));

// detection
foreach (["abc", "日本語", mb_convert_encoding("日本語の文章です", 'SJIS'), mb_convert_encoding("日本語の文章です", 'EUC-JP'), mb_convert_encoding("Привет мир", 'KOI8-R'), "\xef\xbb\xbfbom"] as $s) {
    var_dump(mb_detect_encoding($s, ['ASCII', 'UTF-8', 'SJIS', 'EUC-JP', 'KOI8-R', 'Windows-1251'], true));
    var_dump(mb_detect_encoding($s, 'auto'));
}
var_dump(mb_detect_encoding("\x80abc", mb_list_encodings()));
mb_detect_order(['UTF-8', 'SJIS']);
var_dump(mb_detect_order(), mb_convert_encoding(mb_convert_encoding("テスト", 'SJIS'), 'UTF-8', 'auto'));

// case mapping and folding
foreach (["ǅungla İstanbul ΣΑΣ ὈΔΥΣΣΕΎΣ", "ﬁnance straße ŉ", "ⓐⓑⓒ ΰ"] as $s) {
    for ($mode = 0; $mode < 8; $mode++) echo $mode, ' ', mb_convert_case($s, $mode), "\n";
}
var_dump(mb_strtoupper("i ı", 'ISO-8859-9'), mb_stripos("ΣΑΣ", "σ"), mb_strripos("Straße STRASSE", "straße"));
var_dump(mb_ucfirst("ǆemal"), mb_lcfirst("ÉCOLE"), mb_ucfirst(""), mb_trim("\u{3000} x \u{2003}"), mb_rtrim("xyzzy", "zy"));

// positions, cuts and widths in multibyte encodings
$sjis = mb_convert_encoding("あいうえおabcかきくけこ", 'SJIS');
var_dump(mb_strpos($sjis, mb_convert_encoding("か", 'SJIS'), 0, 'SJIS'), mb_strrpos($sjis, 'b', -3, 'SJIS'));
var_dump(bin2hex(mb_substr($sjis, 3, 4, 'SJIS')), bin2hex(mb_strcut($sjis, 3, 5, 'SJIS')), mb_substr_count($sjis, mb_convert_encoding("き", 'SJIS'), 'SJIS'));
var_dump(array_map('bin2hex', mb_str_split($sjis, 4, 'SJIS')), mb_str_split("aé😀b", 2));
var_dump(mb_strimwidth("日本語のテキストです", 0, 9, "…"), mb_strimwidth("abcdef", 1, 3), bin2hex(mb_strcut("aé😀b", 2, 4)));
var_dump(mb_str_pad("日本", 7, "ab", STR_PAD_BOTH), mb_ord("€"), mb_chr(0x1F600), bin2hex(mb_chr(0x3042, 'SJIS')), mb_chr(0xD800));

// kana and entities
foreach (['KV', 'k', 'h', 'C', 'c', 'A', 'a', 'R', 'r', 'N', 'n', 'S', 's', 'H', 'V'] as $mode) {
    echo $mode, ' ', mb_convert_kana("ｱｲｳｴｵ ｶﾞｷﾞ ＡＢＣ abc １２３ 123 あいう アイウ　", $mode), "\n";
}
try {
    mb_convert_kana("x", "Ss");
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
$map = [0x80, 0x10ffff, 0, 0x1fffff];
var_dump(mb_encode_numericentity("aé€😀", $map, 'UTF-8'), mb_encode_numericentity("aé€", $map, 'UTF-8', true));
var_dump(mb_decode_numericentity("&#233;&#x20AC;&#128512;&#xZZ;&#99999999999;&#38", $map, 'UTF-8'));

// settings
var_dump(mb_internal_encoding(), mb_language(), mb_get_info('mail_charset'), mb_encoding_aliases('SJIS'), mb_preferred_mime_name('sjis-win'));
mb_language('Japanese');
var_dump(mb_get_info('mail_charset'), mb_get_info('detect_order'));
$a = "テスト";
$b = ["x" => "日本"];
var_dump(mb_convert_variables('SJIS', 'UTF-8', $a, $b), bin2hex($a), bin2hex($b["x"]));
