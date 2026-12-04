<?php
// the temporaries of a SimpleXMLElement property chain are freed as each
// read ends, so the next read reuses their handles as php's do
$a = new SimpleXMLElement('<a><b><c><v>1</v></c></b></a>');
$c = $a->b->c;
echo spl_object_id($c), "\n";
$d = $a->b;
echo spl_object_id($d), "\n";
$e = $a->b->c->v;
echo spl_object_id($e), "\n";
unset($c, $d, $e);
$f = $a->b->c->children();
echo spl_object_id($f), "\n";
foreach ($a->b->c->children() as $v) {
    echo spl_object_id($v), "\n";
}
