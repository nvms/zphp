<?php
// an exception a libxml callback raises belongs to the call that set libxml
// running: it is thrown there, and later calls into libxml start clean
$w = new XMLWriter();
try {
    $w->openUri('');
    echo "no exception\n";
} catch (ValueError $e) {
    echo get_class($e), "\n";
}
try {
    xmlwriter_open_uri('');
    echo "no exception\n";
} catch (ValueError $e) {
    echo get_class($e), "\n";
}
$d = new DOMDocument();
$d->loadXML('<a><b>x</b></a>');
echo $d->documentElement->textContent, "\n";
var_dump((new DOMImplementation())->hasFeature('core', '1.0'));
