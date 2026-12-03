<?php
// a client's captured peer certificate and chain stay usable after the
// handshake, its peer name check failing or not, and peer_fingerprint
// compares the certificate's digests
$dir = __DIR__ . '/fixtures/tls';
set_error_handler(function (int $level, string $message) {
    echo "warning: ", preg_replace(['/:\d+\b/', '/ in \S+ on line \d+/'], [':PORT', ''], $message), "\n";
    return true;
});

$server = stream_socket_server("tls://127.0.0.1:0", $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => ['local_cert' => "$dir/server.pem"]]));
$name = stream_socket_get_name($server, false);
$pid = pcntl_fork();
if ($pid === 0) {
    set_error_handler(fn () => true);
    for ($i = 0; $i < 4; $i++) {
        $conn = @stream_socket_accept($server, 10);
        if ($conn) @fclose($conn);
    }
    exit(0);
}
fclose($server);

$serverCert = file_get_contents("$dir/server-cert.pem");
function connect(string $name, array $ssl) {
    $ctx = stream_context_create(['ssl' => $ssl]);
    $client = stream_socket_client("ssl://$name", $errno, $errstr, 5, STREAM_CLIENT_CONNECT, $ctx);
    return [$client, stream_context_get_options($ctx)['ssl']];
}

[$client, $opts] = connect($name, ['cafile' => "$dir/ca.pem", 'peer_name' => 'wrong.example', 'capture_peer_cert' => true, 'capture_peer_cert_chain' => true]);
var_dump($client, $opts['peer_certificate'], openssl_x509_parse($opts['peer_certificate'])['subject']);
var_dump(count($opts['peer_certificate_chain']), openssl_x509_export($opts['peer_certificate'], $pem), $pem === $serverCert);

[$client, $opts] = connect($name, ['cafile' => "$dir/ca.pem", 'capture_peer_cert' => true]);
var_dump(is_resource($client), openssl_x509_parse($opts['peer_certificate'])['subject']['CN']);
fclose($client);

$sha256 = openssl_x509_fingerprint($serverCert, 'sha256');
[$client] = connect($name, ['cafile' => "$dir/ca.pem", 'peer_fingerprint' => ['sha256' => $sha256]]);
var_dump(is_resource($client));
fclose($client);
[$client] = connect($name, ['cafile' => "$dir/ca.pem", 'peer_fingerprint' => ['nope' => $sha256]]);
var_dump($client);
pcntl_waitpid($pid, $status);
