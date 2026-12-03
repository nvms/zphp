<?php
// the grapheme_* functions, ported from php's grapheme/grapheme_string.cpp

$s = "e\u{301}a\u{308}o";
var_dump(grapheme_strlen($s), grapheme_strlen("abc\r\n"), grapheme_strlen("\xff"));
var_dump(intl_get_error_message());

var_dump(bin2hex(grapheme_strrev($s)), grapheme_strrev('abc'), grapheme_strrev(''));
var_dump(grapheme_str_split($s), grapheme_str_split("abcde", 2), grapheme_str_split(''));
try {
    grapheme_str_split('x', 0);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

// positions count graphemes; ASCII haystacks take php's byte shortcuts
var_dump(grapheme_strpos($s, "o"), grapheme_strpos($s, "a\u{308}"), grapheme_strpos($s, "a"));
var_dump(grapheme_stripos("ÉCOLE École", "école", 1), grapheme_strripos("ÉCOLE École", "école"));
var_dump(grapheme_strrpos("abcabc", "b", -3), grapheme_strrpos("abcabc", "b", 2));
var_dump(grapheme_strpos("abc", "", 1), grapheme_strrpos("abc", ""), grapheme_strpos("äbc", "", -1));
var_dump(grapheme_strpos("abc", "x\u{301}"));
foreach ([4, -4] as $off) {
    try {
        grapheme_strpos("abc", "a", $off);
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
    try {
        grapheme_strrpos("äbc", "a", $off);
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
}
try {
    grapheme_strpos("äbcd", "b", 0, "a\0b");
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

var_dump(grapheme_strstr($s, "a\u{308}") === "a\u{308}o", grapheme_strstr($s, "a\u{308}", true) === "e\u{301}");
var_dump(grapheme_stristr("ABC äBC", "Äbc"), grapheme_strstr("abc", "x"));

// substr in graphemes
var_dump(grapheme_substr($s, 1), grapheme_substr($s, -1), grapheme_substr($s, 1, -1), grapheme_substr($s, 5), grapheme_substr($s, 0, 0));
var_dump(grapheme_substr("abcdef", -3, 2), grapheme_substr("abcdef", 2, null), grapheme_substr("abc", 10));
try {
    grapheme_substr("abc", PHP_INT_MAX);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

// extract, with $next
var_dump(grapheme_extract($s, 2, GRAPHEME_EXTR_COUNT, 0, $next), $next);
var_dump(grapheme_extract($s, 4, GRAPHEME_EXTR_MAXBYTES, 0, $next), $next);
var_dump(grapheme_extract($s, 3, GRAPHEME_EXTR_MAXCHARS, 1, $next), $next);
var_dump(grapheme_extract("abcdef", 2, GRAPHEME_EXTR_COUNT, -3, $next), $next);
var_dump(grapheme_extract("abc", 1, GRAPHEME_EXTR_COUNT, 5, $next), $next, intl_get_error_message());
var_dump(grapheme_extract("abc", 0));
try {
    grapheme_extract("abc", 1, 9, 1, $next);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
var_dump($next);
class Holder { public string $p = 'x'; }
$h = new Holder;
$ref =& $h->p;
grapheme_extract("hello", 3, next: $ref);
var_dump($h);

var_dump(grapheme_levenshtein("kitten", "sitting"), grapheme_levenshtein($s, "eao"), grapheme_levenshtein("", "abc", 2), grapheme_levenshtein("abc", "", 1, 1, 3));
var_dump(grapheme_levenshtein("ab", "abc", 1, 5, 1));
try {
    grapheme_levenshtein("a", "b", 0);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
