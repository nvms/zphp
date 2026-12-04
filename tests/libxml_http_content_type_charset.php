<?php
// a document libxml loads over http without an encoding declaration is
// decoded with the charset of the response's Content-Type, parsed strictly
// (a malformed header names none), from the last response after redirects

$body = "<?xml version=\"1.0\"?>\n<root>\xE4\xF6\xFC</root>\n";
$types = [
    'text/xml; charset=ISO-8859-1',
    'text/xml; charset=ISO-8859-1; foo=bar',
    'text/xml; charset="ISO-8859-1" ; foo=bar',
    'text/xml;foo=bar;CHARSET="ISO\-8859-1"',
    'text/xml; charset=nonsense-charset',
    'text/xml',
    'text/xml; charset=',
    'text; charset=ISO-8859-1',
];
$responses = [];
foreach ($types as $type) {
    $responses[] = "HTTP/1.0 200 OK\r\nContent-Type: $type\r\n\r\n$body";
}
// the redirect's own type doesn't count
$responses[] = "HTTP/1.0 302 Found\r\nContent-Type: text/html; charset=ISO-8859-1\r\nLocation: /next\r\n\r\n";
$responses[] = "HTTP/1.0 200 OK\r\nContent-Type: text/xml\r\n\r\n$body";
$responses[] = "HTTP/1.0 302 Found\r\nContent-Type: text/html\r\nLocation: /next\r\n\r\n";
$responses[] = "HTTP/1.0 200 OK\r\nContent-Type: text/xml; charset=ISO-8859-1\r\n\r\n$body";

$server = stream_socket_server('tcp://127.0.0.1:0', $errno, $errstr);
$addr = stream_socket_get_name($server, false);
$pid = pcntl_fork();
if ($pid === 0) {
    foreach ($responses as $response) {
        $conn = stream_socket_accept($server, 10);
        if (!$conn) break;
        while (($line = fgets($conn)) !== false) {
            if ($line === "\r\n") break;
        }
        fwrite($conn, $response);
        fclose($conn);
    }
    exit(0);
}
fclose($server);

libxml_use_internal_errors(true);
foreach (array_merge($types, ['redirect to no charset', 'redirect to latin1']) as $label) {
    $doc = new DOMDocument();
    $ok = $doc->load("http://$addr/doc");
    echo str_pad($label, 45), $ok ? bin2hex($doc->documentElement->textContent) : 'failed', "\n";
    libxml_clear_errors();
}
pcntl_waitpid($pid, $status);
