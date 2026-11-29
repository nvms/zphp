<?php
// a value given through call_user_func(_array) or reflection to each
// position of a by-reference variadic warns, unnamed as php names them
function r($a, &...$r) { echo count($r), "\n"; }
function fixed(&$a, $b, &$c) { echo "fixed\n"; }
class C {
    static function s(&...$all) { echo count($all), "\n"; }
    function m($x, &$y, &...$z) { echo count($z), "\n"; }
}
call_user_func_array('r', [1, 2, 3]);
call_user_func('r', 1, 2, 3);
(new ReflectionFunction('r'))->invoke(1, 2, 3);
(new ReflectionFunction('r'))->invokeArgs([1, 2, 3, 4]);
call_user_func_array('C::s', [1, 2]);
call_user_func_array([new C, 'm'], [1, 2, 3, 4]);
(new ReflectionMethod('C', 'm'))->invoke(new C, 1, 2, 3);
call_user_func_array('fixed', [1, 2, 3]);
$v = 1;
call_user_func_array('r', [1, &$v, 3]);
call_user_func_array('r', [1, 'k' => 2]);
$f = function (&...$q) { echo count($q), "\n"; };
call_user_func($f, 1, 2);
call_user_func_array('r', [1, ...range(2, 300)]);
call_user_func_array([new C, "m"], ["z1" => 1, "y" => 2, "x" => 0]);
call_user_func([new C, "m"], 0, z1: 1, y: 2);
(new ReflectionMethod("C", "m"))->invoke(new C, 0, z1: 1, y: 2);
call_user_func_array('r', [1, 2, 3, 'k' => 2, 'j' => 3]);
call_user_func_array('r', ['k' => 2, 'a' => 3]);
call_user_func_array('C::s', ['k' => 2, 'j' => 3]);
(new ReflectionFunction('r'))->invokeArgs(['k' => 2, 'a' => 3, 'j' => 1]);
