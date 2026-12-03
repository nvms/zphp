<?php
// openssl_error_string() after the TLS stream layer failed: what openssl
// left queued (a bad certificate file, an over-long session id context, a
// cipher list it can't match) is there; what a handshake's warning reported
// is not
$dir = __DIR__ . '/fixtures/tls';
function drain(string $label): void
{
    $all = [];
    while (($e = openssl_error_string()) !== false) $all[] = $e;
    echo "$label: ", count($all), " ", json_encode($all), "\n";
}
drain('start');
// a server whose local_cert isn't a certificate
$s = @stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => ['local_cert' => __FILE__, 'session_cache' => true]]));
var_dump($s);
drain('bad local_cert at listen');
// session id context too long
$s = @stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => ['local_cert' => "$dir/server.pem", 'session_cache' => true, 'session_id_context' => str_repeat('x', 40)]]));
var_dump(is_resource($s));
drain('long session_id_context');
// a client against a plain server
$plain = stream_socket_server('tcp://127.0.0.1:0');
$name = stream_socket_get_name($plain, false);
$pid = pcntl_fork();
if ($pid === 0) {
    $c = stream_socket_accept($plain, 5);
    fread($c, 100);
    fwrite($c, "HTTP/1.0 400 Bad\r\n\r\n");
    fread($c, 100);
    exit(0);
}
var_dump(@stream_socket_client("tls://$name", $errno, $errstr, 5, STREAM_CLIENT_CONNECT, stream_context_create(['ssl' => ['verify_peer' => false]])));
drain('handshake against http');
pcntl_waitpid($pid, $st);
// bad ciphers
var_dump(@stream_socket_client("tls://$name", $errno, $errstr, 1, STREAM_CLIENT_CONNECT, stream_context_create(['ssl' => ['ciphers' => 'NOPE']])));
drain('bad ciphers');
// an import that fails
try { Openssl\Session::import('x'); } catch (Throwable $e) {}
drain('session import');
try { Openssl\Session::import('x', OPENSSL_ENCODING_DER); } catch (Throwable $e) {}
drain('session import der');
