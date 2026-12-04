<?php
// a stream libxml opened for a writer or reader can't be closed by fclose()
$file = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'zphp_libxml_no_fclose_' . getmypid() . '.xml';
$w = new XMLWriter();
$w->openUri($file);
$w->startElement('root');
$resources = get_resources('stream');
var_dump(fclose(end($resources)));
$w->writeElement('child', 'text');
$w->endElement();
$w->flush();
unset($w);
echo file_get_contents($file), "\n";

$r = new XMLReader();
$r->open($file);
$resources = get_resources('stream');
var_dump(fclose(end($resources)));
while ($r->read()) {
    if ($r->nodeType === XMLReader::TEXT) var_dump($r->value);
}
$r->close();
unlink($file);
