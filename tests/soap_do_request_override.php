<?php
// every request goes through $this->__doRequest(), which a subclass replaces
// to supply the response without any network
class LocalClient extends SoapClient {
    public array $seen = [];
    function __doRequest($request, $location, $action, $version, $one_way = false, ?string $uriParserClass = null): ?string {
        $this->seen[] = [$location, $action, $version, $one_way, str_contains($request, 'ping')];
        return '<?xml version="1.0" encoding="UTF-8"?><SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/"><SOAP-ENV:Body><ns1:pingResponse xmlns:ns1="urn:t"><return>pong</return></ns1:pingResponse></SOAP-ENV:Body></SOAP-ENV:Envelope>';
    }
}
$c = new LocalClient(null, ['location' => 'http://127.0.0.1:9/never', 'uri' => 'urn:t']);
var_dump($c->ping());
var_dump($c->seen);
var_dump(method_exists('SoapClient', '__doRequest'));

// with exceptions off, a fault is returned instead of thrown
class FaultClient extends SoapClient {
    function __doRequest($request, $location, $action, $version, $one_way = false, ?string $uriParserClass = null): ?string {
        return '<?xml version="1.0" encoding="UTF-8"?><SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/"><SOAP-ENV:Body><SOAP-ENV:Fault><faultcode>SOAP-ENV:Server</faultcode><faultstring>boom</faultstring></SOAP-ENV:Fault></SOAP-ENV:Body></SOAP-ENV:Envelope>';
    }
}
$f = new FaultClient(null, ['location' => 'http://127.0.0.1:9/never', 'uri' => 'urn:t', 'exceptions' => false]);
$r = $f->ping();
var_dump($r instanceof SoapFault, $r->faultstring, $r->faultcode);
$f = new FaultClient(null, ['location' => 'http://127.0.0.1:9/never', 'uri' => 'urn:t']);
try { $f->ping(); } catch (SoapFault $e) { var_dump($e->getMessage()); }
