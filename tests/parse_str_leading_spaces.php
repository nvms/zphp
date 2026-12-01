<?php
// php_register_variable_ex skips leading spaces in a variable name and
// drops a name that is empty after them, for parse_str and mb_parse_str
foreach (["+fubar=1&%20%20x=2", "  foo[]=abc&foo[]=def&+=3&%20=4", " a.b c=5&++[]=6", "=7&+[x]=8"] as $q) {
    parse_str($q, $a);
    var_dump($a);
    var_dump(mb_parse_str($q, $b), $a === $b);
}
var_dump(mb_parse_str("", $c), $c);
