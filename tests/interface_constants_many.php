<?php
// constants reached through a class implementing more than 64 interfaces,
// and through an interface extending as many
$n = 90;
$code = '';
for ($i = 0; $i < $n; $i++) $code .= "interface I$i { const K$i = $i * 2; }\n";
$names = [];
for ($i = 0; $i < $n; $i++) $names[] = "I$i";
$code .= "class C implements " . implode(', ', $names) . " {}\n";
$code .= "interface Big extends " . implode(', ', $names) . " {}\n";
$code .= "class D implements Big {}\n";
$code .= "class E extends D {}\n";
eval($code);
echo C::K0, ' ', C::K63, ' ', C::K64, ' ', C::K89, "\n";
echo Big::K70, ' ', D::K88, ' ', E::K89, "\n";
$k = 'K75';
echo constant("C::$k"), ' ', constant("E::$k"), "\n";
$o = new E;
echo $o::K80, "\n";
echo count(class_implements('C')), ' ', count((new ReflectionClass('E'))->getConstants()), "\n";
try { echo C::K90; } catch (Error $e) { echo $e->getMessage(), "\n"; }
