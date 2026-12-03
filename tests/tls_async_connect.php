<?php
// an asynchronous connect over a crypto transport: the handshake waits for
// the connection and leaves a blocking stream (php's bug #48182)
$dir = __DIR__ . '/fixtures/tls';
$server = stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => ['local_cert' => "$dir/server.pem"]]));
$name = stream_socket_get_name($server, false);
$pid = pcntl_fork();
if ($pid === 0) {
    $conn = stream_socket_accept($server, 10);
    $line = fgets($conn);
    fwrite($conn, "got: $line");
    fread($conn, 10);
    exit(0);
}
fclose($server);
$client = stream_socket_client("ssl://$name", $errno, $errstr, 10, STREAM_CLIENT_CONNECT | STREAM_CLIENT_ASYNC_CONNECT, stream_context_create(['ssl' => ['cafile' => "$dir/ca.pem", 'peer_name' => 'localhost']]));
$meta = stream_get_meta_data($client);
var_dump($meta['blocked'], $meta['crypto']['protocol']);
fwrite($client, "Sending data over to SSL server in async mode\n");
var_dump(fgets($client));
fclose($client);
pcntl_waitpid($pid, $status);
