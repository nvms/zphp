<?php
// ext/xml's parser on libxml: handlers, xml_parse_into_struct, options,
// namespaces, the default handler and the handler argument checks

$xml = '<?xml version="1.0"?><root a="1"><item id="x">one &amp; two</item><!-- note --><?pi data?><empty/>tail</root>';

echo "-- struct\n";
$p = xml_parser_create();
var_dump(xml_parse_into_struct($p, $xml, $values, $index));
print_r($values);
print_r($index);

echo "-- options\n";
$p = xml_parser_create('ISO-8859-1');
var_dump(xml_parser_get_option($p, XML_OPTION_CASE_FOLDING), xml_parser_get_option($p, XML_OPTION_TARGET_ENCODING));
xml_parser_set_option($p, XML_OPTION_CASE_FOLDING, false);
xml_parser_set_option($p, XML_OPTION_SKIP_WHITE, 1);
xml_parser_set_option($p, XML_OPTION_SKIP_TAGSTART, 2);
xml_parser_set_option($p, XML_OPTION_TARGET_ENCODING, 'us-ascii');
var_dump(xml_parser_get_option($p, XML_OPTION_SKIP_TAGSTART), xml_parser_get_option($p, XML_OPTION_TARGET_ENCODING));
xml_parse_into_struct($p, "<doc>\n  <name>caf\xc3\xa9</name>\n</doc>", $values);
print_r($values);
var_dump(xml_parser_set_option($p, XML_OPTION_SKIP_TAGSTART, -1));
try {
    xml_parser_set_option($p, 99, 1);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
try {
    xml_parser_create('UTF-16');
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}

echo "-- handlers\n";
class Collector
{
    public array $events = [];
    public function start($parser, $name, $attrs) { $this->events[] = "start $name " . json_encode($attrs); }
    public function end($parser, $name) { $this->events[] = "end $name"; }
    public function text($parser, $data) { $this->events[] = "text " . json_encode($data); }
    public function pi($parser, $target, $data) { $this->events[] = "pi $target $data"; }
    public function other($parser, $data) { $this->events[] = "default " . json_encode($data); }
}
$c = new Collector();
$p = xml_parser_create();
xml_set_element_handler($p, [$c, 'start'], [$c, 'end']);
xml_set_character_data_handler($p, [$c, 'text']);
xml_set_processing_instruction_handler($p, [$c, 'pi']);
xml_set_default_handler($p, [$c, 'other']);
var_dump(xml_parse($p, $xml, true), xml_get_error_code($p), xml_error_string(xml_get_error_code($p)));
echo implode("\n", $c->events), "\n";

echo "-- namespaces\n";
$events = [];
$p = xml_parser_create_ns('UTF-8', '#');
xml_set_element_handler($p, function ($p, $name, $attrs) use (&$events) {
    $events[] = "start $name " . json_encode($attrs);
}, function ($p, $name) use (&$events) {
    $events[] = "end $name";
});
xml_set_start_namespace_decl_handler($p, function ($p, $prefix, $uri) use (&$events) {
    $events[] = "ns " . var_export($prefix, true) . " $uri";
});
xml_parse($p, '<x:a xmlns:x="urn:x" xmlns="urn:d" x:k="v"><b/></x:a>', true);
echo implode("\n", $events), "\n";

echo "-- errors\n";
$p = xml_parser_create();
foreach ([[], new stdClass()] as $bad) {
    try {
        xml_set_character_data_handler($p, $bad);
    } catch (TypeError $e) {
        echo $e->getMessage(), "\n";
    }
}
try {
    xml_set_element_handler($p, 'strlen', []);
} catch (TypeError $e) {
    echo $e->getMessage(), "\n";
}
try {
    xml_set_element_handler($p, 'no_such_function', null);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
var_dump(xml_error_string(0), xml_error_string(76), xml_error_string(-1), xml_error_string(1000));
try {
    new XMLParser();
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
try {
    clone $p;
} catch (Error $e) {
    echo $e->getMessage(), "\n";
}
var_dump(XML_SAX_IMPL, XML_OPTION_PARSE_HUGE, XML_ERROR_EXTERNAL_ENTITY_HANDLING);

echo "-- exception in a handler\n";
$p = xml_parser_create();
xml_set_element_handler($p, function () {
    throw new Exception('stop');
}, null);
try {
    xml_parse($p, '<a><b/><c/></a>', true);
} catch (Exception $e) {
    echo $e->getMessage(), "\n";
}
