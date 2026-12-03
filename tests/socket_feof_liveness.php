<?php
// feof() on a socket asks the socket whether the peer is gone, as php's
// liveness check does: a peer that closed after its data has been read is
// eof at once, before a read finds nothing
$server = stream_socket_server('tcp://127.0.0.1:0');
$name = stream_socket_get_name($server, false);
var_dump(feof($server));

$client = stream_socket_client("tcp://$name");
$conn = stream_socket_accept($server);
var_dump(feof($client), feof($conn));

fwrite($conn, "xx");
fclose($conn);
stream_set_blocking($client, false);
$got = '';
while (strlen($got) < 2) {
    $got .= fread($client, 2);
}
var_dump($got);
// stream_get_meta_data reports the socket's flag without asking
var_dump(stream_get_meta_data($client)['eof']);
var_dump(feof($client));
var_dump(stream_get_meta_data($client)['eof']);
fclose($client);

// a blocking socket the peer shut down for writing
$client = stream_socket_client("tcp://$name");
$conn = stream_socket_accept($server);
fwrite($conn, "abc");
stream_socket_shutdown($conn, STREAM_SHUT_WR);
var_dump(fread($client, 3), feof($client));
var_dump(feof($conn));
fclose($conn);
fclose($client);

// a listener with a connection waiting
$pending = stream_socket_client("tcp://$name");
usleep(50000);
var_dump(feof($server));
fclose($pending);
fclose($server);

// udp
$udp = stream_socket_server('udp://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND);
var_dump(feof($udp));
