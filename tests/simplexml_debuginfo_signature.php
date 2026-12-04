<?php
// SimpleXMLElement::__debugInfo is a declared method: no parameters, an array
try {
    (new SimpleXMLElement("<a/>"))->__debugInfo(1);
} catch (Error $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
$m = new ReflectionMethod("SimpleXMLElement", "__debugInfo");
echo $m->getNumberOfParameters(), " ", $m->getReturnType(), "\n";
