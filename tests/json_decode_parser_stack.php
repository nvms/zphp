<?php
// json_decode runs php's bison parser, whose stack holds 10000 states
// (YYMAXDEPTH): nesting that needs more fails as a syntax error whatever
// the depth argument allows, and the depth check comes first below it
function report($label, $json, $depth = 512, $flags = 0) {
    $r = json_decode($json, null, $depth, $flags);
    $shape = is_array($r) ? 'array' : (is_object($r) ? 'object' : var_export($r, true));
    echo str_pad($label, 28), $shape, ' ', json_last_error(), ' ', json_last_error_msg(), "\n";
}
$big = PHP_INT_MAX >> 33;
foreach ([4997, 4998, 4999, 5000, 6000] as $n) {
    report("arrays $n", str_repeat('[', $n) . str_repeat(']', $n), $big);
}
foreach ([2498, 2499, 2500, 4000] as $n) {
    report("objects $n", str_repeat('{"a":', $n) . '1' . str_repeat('}', $n), $big, JSON_OBJECT_AS_ARRAY);
}
foreach ([1665, 1666, 1667] as $n) {
    report("mixed $n", str_repeat('[{"k":', $n) . 'null' . str_repeat('}]', $n), $big, JSON_OBJECT_AS_ARRAY);
}
// one element arrays need a state per element too
foreach ([2498, 2499, 2500] as $n) {
    report("filled $n", str_repeat('[1,', $n) . '2' . str_repeat(']', $n), $big);
}
// the depth argument still applies first
report('depth 100 of 5000', str_repeat('[', 5000) . str_repeat(']', 5000), 100);
report('depth 4998 of 4998', str_repeat('[', 4998) . str_repeat(']', 4998), 4998);
report('depth 4997 of 4998', str_repeat('[', 4998) . str_repeat(']', 4998), 4997);
// an unclosed deep document
report('unclosed 6000', str_repeat('[', 6000), $big);
report('unclosed 100', str_repeat('[', 100), $big);
// errors past the limit at the end of the stack
report('mismatch', str_repeat('[', 3) . '}', $big);
report('mismatch deep', str_repeat('[', 4000) . '}', $big);
report('objects shallow', str_repeat('{"a":', 20) . '1' . str_repeat('}', 20), $big);
report('objects unclosed', str_repeat('{"a":', 20) . '1' . str_repeat('}', 19), $big);
report('bad key', '{"\u0000a":1}', $big);
report('bad key assoc', '{"\u0000a":1}', $big, JSON_OBJECT_AS_ARRAY);
report('trailing', '[1] x', $big);
report('empty', '', $big);
report('utf8', "[\"\xff\"]", $big);
report('utf8 ignored', "[\"\xff\"]", $big, JSON_INVALID_UTF8_IGNORE);
// as an exception
try {
    json_decode(str_repeat('[', 5000) . str_repeat(']', 5000), true, $big, JSON_THROW_ON_ERROR);
} catch (JsonException $e) {
    echo get_class($e), ' ', $e->getCode(), ' ', $e->getMessage(), "\n";
}
try {
    json_decode(str_repeat('[', 50) . str_repeat(']', 50), true, 10, JSON_THROW_ON_ERROR);
} catch (JsonException $e) {
    echo get_class($e), ' ', $e->getCode(), ' ', $e->getMessage(), "\n";
}
// json_validate shares the parser and its limit
foreach ([4998, 4999] as $n) {
    var_dump(json_validate(str_repeat('[', $n) . str_repeat(']', $n), $big));
    echo json_last_error(), ' ', json_last_error_msg(), "\n";
}
var_dump(json_validate('{"a":[1,2,{"b":null}]}'), json_validate('{"a":[1,2,{"b":null]}'), json_last_error_msg());
// the depth argument's own range
foreach ([0, -1, PHP_INT_MAX] as $d) {
    try { json_decode('[]', true, $d); } catch (ValueError $e) { echo $e->getMessage(), "\n"; }
}
// values freed on every error path
$deep = json_decode(str_repeat('[', 4997) . str_repeat(']', 4997), true, $big);
$count = 0;
while (is_array($deep) && $deep) { $deep = $deep[0]; $count++; }
echo $count, "\n";
var_dump(json_decode('{"a":{"b":[1,"x",{"c":2}]},"d":"e"}', true));
var_dump(json_decode('[1,{"a":"b"},"str",[]', true), json_last_error_msg());
var_dump(json_decode('{"a":1,"a":2,"":3}'));
// what an error frees is gone before the exception is made
foreach (['{', '{"a":{"b":', '[{"a":1},{"b":', '{"a":1]'] as $json) {
    try { json_decode($json, false, 512, JSON_THROW_ON_ERROR); } catch (JsonException $e) { echo spl_object_id($e), ' ', $e->getMessage(), "\n"; }
    unset($e);
}
