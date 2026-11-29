<?php
// built-ins given named arguments after more than 256 positional ones
function show(callable $f) { try { $f(); } catch (Throwable $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; } }
show(fn() => var_dump(max(...range(1, 300))));
show(fn() => var_dump(strlen(sprintf(str_repeat('%d', 300), ...range(1, 299), values: 1))));
show(fn() => var_dump(str_pad(...range(1, 300), pad_type: 1)));
show(fn() => var_dump(count(array_merge(...array_fill(0, 300, [1]), x: [2]))));
show(fn() => var_dump(DateTime::createFromFormat(...range(1, 300), format: 'Y')));
show(fn() => var_dump(new ArrayObject(...range(1, 300), flags: 0)));
show(fn() => var_dump(call_user_func_array('str_pad', [...range(1, 300), 'pad_type' => 1])));
show(fn() => var_dump(call_user_func_array('max', [...range(1, 300), 'x' => 1])));
show(fn() => var_dump((new ReflectionFunction('str_pad'))->invoke(...range(1, 300), pad_type: 1)));
show(fn() => var_dump((new ReflectionFunction('max'))->invoke(...range(1, 300))));
$o = new ArrayObject([]);
show(fn() => var_dump($o->setFlags(...range(1, 300), flags: 1)));
echo "-- by reference\n";
show(fn() => var_dump(call_user_func_array('sscanf', [implode(' ', range(1, 258)), str_repeat('%d ', 258), ...range(1, 258)])));
$vars = array_fill(0, 300, null);
$refs = [];
foreach ($vars as $i => &$v) $refs[] = &$v;
unset($v);
sscanf(implode(' ', range(1, 300)), str_repeat('%d ', 300), ...$refs);
echo $vars[0], ' ', $vars[255], ' ', $vars[299], "\n";
