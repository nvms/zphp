<?php
// objects of one class compare slot by slot, so a private property that
// shares its name with an ancestor's private one is compared with the same
// slot of the other object (zend_std_compare_objects), not the first slot
// of that name
class A { private $p = 1; public function setA($v) { $this->p = $v; } }
class B extends A { private $p = 2; public function setB($v) { $this->p = $v; } }
$x = new B;
$y = new B;
var_dump($x == $y, $x <=> $y);
$copy = unserialize(serialize($x));
var_dump($copy == $x);
$y->setB(3);
var_dump($x == $y, $x <=> $y, $y <=> $x);
$y->setB(2);
$y->setA(0);
var_dump($x == $y, $x <=> $y, $y <=> $x);
$x->setA(0);
var_dump($x == $y);
var_dump(new B == new A, new A == new B);
