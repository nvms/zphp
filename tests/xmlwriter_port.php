<?php
// XMLWriter as php_xmlwriter.c has it: the static constructors, streams,
// the dtd writers, flush and the argument checks of both call styles

$w = XMLWriter::toMemory();
var_dump($w->flush(empty: false));
$w->startDocument('1.0', 'UTF-8', 'yes');
$w->startDtd('root', '-//X//DTD Y//EN', 'y.dtd');
$w->writeDtdElement('root', '(item*)');
$w->startDtdAttlist('item');
$w->text('id CDATA #IMPLIED');
$w->endDtdAttlist();
$w->writeDtdEntity('ent', 'value');
$w->writeDtdEntity('pent', 'pv', true);
$w->startDtdEntity('ext', false);
$w->text('x');
$w->endDtdEntity();
$w->endDtd();
$w->setIndent(true);
$w->setIndentString('  ');
$w->startElementNs('p', 'root', 'urn:p');
$w->writeAttributeNs('q', 'k', 'urn:q', 'v');
$w->writeElement('empty');
$w->writeElement('full', 'text & more');
$w->writeElementNs('p', 'ns', null, 'in p');
$w->startCdata();
$w->text('cdata ]]> body');
$w->endCdata();
$w->writePi('target', 'data');
$w->startComment();
$w->text('comment');
$w->endComment();
$w->writeRaw('<raw/>');
$w->fullEndElement();
$w->endDocument();
var_dump($w->flush(empty: false) === $w->outputMemory(false));
echo $w->outputMemory();
var_dump($w->outputMemory());

echo "-- procedural\n";
$p = xmlwriter_open_memory();
xmlwriter_start_element($p, 'a');
xmlwriter_write_attribute($p, 'x', '1');
xmlwriter_end_element($p);
var_dump(xmlwriter_output_memory($p));
foreach (['xmlwriter_start_element', 'xmlwriter_start_attribute', 'xmlwriter_start_pi'] as $f) {
    try {
        $f($p, '1bad');
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
}
foreach (['startElement', 'writeDtdEntity', 'startElementNs'] as $m) {
    try {
        $m === 'startElementNs' ? $w->$m(null, '1bad', null) : ($m === 'writeDtdEntity' ? $w->$m('1bad', 'c') : $w->$m('1bad'));
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
}

echo "-- uninitialized\n";
$u = new XMLWriter();
try {
    $u->startElement('a');
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
var_dump($u->openMemory(), $u->writeElement('b'), $u->outputMemory());

echo "-- streams\n";
$h = fopen('php://memory', 'w+');
$s = XMLWriter::toStream($h);
$s->writeElement('streamed', 'yes');
var_dump($s->flush());
rewind($h);
var_dump(stream_get_contents($h));
fclose($h);
$s->writeElement('after');
var_dump($s->flush());
try {
    XMLWriter::toStream($h);
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}

class Custom extends XMLWriter
{
    public function __construct(public string $tag = 'made')
    {
        echo "constructed\n";
    }
}
$c = Custom::toMemory();
var_dump(get_class($c), $c->tag);
$c->writeElement($c->tag);
var_dump($c->outputMemory());

class Refusing extends XMLWriter
{
    public function __construct()
    {
        throw new Exception('refused');
    }
}
try {
    Refusing::toMemory();
} catch (Exception $e) {
    echo $e->getMessage(), "\n";
}
try {
    clone $c;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
