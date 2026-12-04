<?php
// SimpleXMLElement's own property and dimension handlers: write fetches that
// create elements, attribute offsets, isset/empty/??, compound assignments,
// nested unsets, comparisons, casts and get_properties

$x = simplexml_load_string('<root a="1" b="2"><item id="x">one</item><item>two</item><empty/><z>0</z><n><m>1</m></n></root>');

echo "-- reads\n";
echo $x->item, "|", $x->item[1], "|", $x['a'], "|", $x->item[0]['id'], "\n";
var_dump(isset($x->item), isset($x->nope), isset($x['a']), isset($x['q']), isset($x->item[1]), isset($x->item[2]));
var_dump(empty($x->z), empty($x->item), empty($x->empty), empty($x->nope), empty($x['a']));
var_dump($x->nope ?? 'default', (string) ($x->item ?? 'none'));
var_dump(count($x->item), count($x), count($x->attributes()));

echo "-- writes\n";
$x->new->sub = 'hello';
$x->item[] = 'three';
$x->item[0]['id'] = 'y';
$x['c'] = '3';
$x->n->m['k'] = 'v';
$x->item[1]['id'] .= 'two';
$i = $x->item;
$i[0]['id'] .= '!';
$x->z = 5;
echo $x->asXML();

echo "-- warnings\n";
$x->item[7] = 'far';
$x->item[-1] = 'neg';
$x['q'][3] = 'x';
try {
    $x->item = [1];
} catch (TypeError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
try {
    $x->item = 'dup';
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    $x->attributes()[] = 'v';
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}

echo "-- unsets\n";
unset($x->z);
unset($x['b']);
unset($x->item[0]['id']);
unset($x->n->m['k']);
unset($x->item[2]);
echo $x->asXML();

echo "-- casts and comparisons\n";
var_dump((bool) $x->empty, (bool) $x->nope, (int) $x->n->m, (float) $x['a'], $x->n->m * 3, $x['a'] + 1.5, -$x['c']);
var_dump($x->item == $x->item, $x->item[0] == $x->item[1], $x == $x, $x->n->m == '1');

class Blank extends SimpleXMLElement
{
    public function __construct() {}
}
$a = new Blank();
$b = new Blank();
var_dump($a == $a, $a == $b, $a == $x);
try {
    $a->foo = 'bar';
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}

echo "-- tables\n";
print_r($x->n);
echo json_encode($x), "\n";
print_r((array) $x->n);
print_r(get_object_vars($x));
print_r(get_object_vars($x->item));

echo "-- iteration\n";
$it = new RecursiveIteratorIterator(new SimpleXMLElement('<r/>'));
var_dump($it->current(), $it->key());
foreach ($x->children() as $name => $child) {
    echo $name, "=", trim((string) $child), "\n";
}
