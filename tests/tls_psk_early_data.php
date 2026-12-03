<?php
// TLS pre-shared keys (psk_client_cb and psk_server_cb returning
// Openssl\Psk) over TLS 1.2 and 1.3, and TLS 1.3 early data (early_data,
// max_early_data, early_data_cb). servers run in a forked child
$dir = __DIR__ . '/fixtures/tls';
// warnings name ephemeral ports, and openssl's error queue reads differently
// from one openssl release to the next
set_error_handler(function (int $level, string $message) {
    echo "warning: ", preg_replace(['/:\d+\b/', '/ in \S+ on line \d+/', '/OpenSSL Error messages:.*/s'], [':PORT', '', 'OpenSSL Error messages: ...'], $message), "\n";
    return true;
});

// a forked server answering $conns connections with $handler
function serve(array $ssl, int $conns, callable $handler): array
{
    $server = stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => $ssl]));
    $name = stream_socket_get_name($server, false);
    $pid = pcntl_fork();
    if ($pid === 0) {
        set_error_handler(fn () => true);
        for ($i = 0; $i < $conns; $i++) {
            try {
                $conn = @stream_socket_accept($server, 10);
            } catch (Throwable $e) {
                continue;
            }
            if ($conn) {
                $handler($conn);
                // the client's close comes first: no reset for unread data
                fread($conn, 10);
                fclose($conn);
            }
        }
        exit(0);
    }
    fclose($server);
    return [$name, $pid];
}

function finish(int $pid): void
{
    pcntl_waitpid($pid, $status);
}

function client(string $name, array $ssl): mixed
{
    try {
        $client = @stream_socket_client("tls://$name", $errno, $errstr, 5, STREAM_CLIENT_CONNECT, stream_context_create(['ssl' => $ssl + ['verify_peer' => false, 'verify_peer_name' => false]]));
    } catch (Throwable $e) {
        return get_class($e) . ": " . $e->getMessage();
    }
    if (!$client) return false;
    $line = trim(fgets($client));
    $meta = stream_get_meta_data($client)['crypto'];
    $params = stream_context_get_params($client);
    fclose($client);
    return [$line, $meta['protocol'], isset($params['options']['ssl']['peer_certificate']), $meta['early_data'] ?? 'none'];
}

$greet = function ($conn) {
    fwrite($conn, stream_get_meta_data($conn)['crypto']['protocol'] . "\n");
};

foreach ([
    'TLSv1.2' => [STREAM_CRYPTO_METHOD_TLSv1_2_SERVER, STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT, 'PSK'],
    'TLSv1.3' => [STREAM_CRYPTO_METHOD_TLSv1_3_SERVER, STREAM_CRYPTO_METHOD_TLSv1_3_CLIENT, null],
] as $label => [$server_method, $client_method, $ciphers]) {
    echo "-- PSK over $label\n";
    $server_ssl = [
        'crypto_method' => $server_method,
        'psk_server_cb' => function ($stream, string $identity): ?Openssl\Psk {
            return match ($identity) {
                'alice' => new Openssl\Psk(str_repeat("\x42", 32)),
                'bob' => new Openssl\Psk('wrong key, wrong length'),
                default => null,
            };
        },
    ];
    $client_ssl = ['crypto_method' => $client_method];
    if ($ciphers) {
        $server_ssl['ciphers'] = $ciphers;
        $client_ssl['ciphers'] = $ciphers;
    }
    [$name, $pid] = serve($server_ssl, 8, $greet);
    $calls = 0;
    foreach ([
        'the right key' => fn ($stream) => new Openssl\Psk(str_repeat("\x42", 32), 'alice'),
        'the wrong key' => fn ($stream) => new Openssl\Psk(str_repeat("\x43", 32), 'bob'),
        'an unknown identity' => fn ($stream) => new Openssl\Psk(str_repeat("\x42", 32), 'carol'),
        'no identity' => fn ($stream) => new Openssl\Psk(str_repeat("\x42", 32)),
        'null' => fn ($stream) => null,
        'a string' => fn ($stream) => 'not a Psk',
        'a throw' => function ($stream) { throw new RuntimeException('boom'); },
        'a counted call' => function ($stream) use (&$calls) {
            $calls++;
            return is_resource($stream) ? new Openssl\Psk(str_repeat("\x42", 32), 'alice') : null;
        },
    ] as $what => $cb) {
        echo "$what: ";
        var_dump(preg_replace('/\\d+ bytes/', 'N bytes', client($name, $client_ssl + ['psk_client_cb' => $cb])));
    }
    var_dump($calls > 0);
    finish($pid);
}

echo "-- PSK callbacks refused\n";
[$name, $pid] = serve(['local_cert' => "$dir/server.pem"], 2, $greet);
var_dump(client($name, ['psk_client_cb' => 'no_such_function']));
var_dump(client($name, ['psk_client_cb' => 42]));
finish($pid);
$identity = str_repeat('A', 512);
$oversized = unserialize(sprintf('O:11:"Openssl\Psk":2:{s:3:"psk";s:4:"pass";s:8:"identity";s:%d:"%s";}', strlen($identity), $identity));
var_dump(strlen($oversized->identity));
[$name, $pid] = serve(['crypto_method' => STREAM_CRYPTO_METHOD_TLSv1_2_SERVER, 'ciphers' => 'PSK', 'psk_server_cb' => fn () => new Openssl\Psk('k')], 1, $greet);
var_dump(preg_replace('/\\d+ bytes/', 'N bytes', client($name, ['crypto_method' => STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT, 'ciphers' => 'PSK', 'psk_client_cb' => fn () => $oversized])));
finish($pid);

echo "-- early data\n";
$early = '';
$chunks = 0;
[$name, $pid] = serve([
    'local_cert' => "$dir/server.pem",
    'session_id_context' => 'compat-early',
    'max_early_data' => 65536,
    'early_data_cb' => function ($stream, string $data) use (&$early, &$chunks) {
        $early .= $data;
        $chunks++;
    },
], 5, function ($conn) use (&$early, &$chunks) {
    $status = stream_get_meta_data($conn)['crypto']['early_data'] ?? 'none';
    fwrite($conn, "early=" . strlen($early) . ":" . md5($early) . " chunks=" . ($chunks > 1 ? 'many' : $chunks) . " status=$status\n");
    $early = '';
    $chunks = 0;
});
$session = null;
var_dump(client($name, ['session_new_cb' => function ($stream, $s) use (&$session) {
    $session = $s;
}]));
var_dump($session->isResumable());
var_dump(client($name, ['session_data' => $session, 'early_data' => 'ping-0rtt']));
var_dump(md5('ping-0rtt'));
// a ticket takes early data once: a new one for more
client($name, ['session_new_cb' => function ($stream, $s) use (&$session) {
    $session = $s;
}]);
var_dump(client($name, ['session_data' => $session, 'early_data' => str_repeat('z', 40000)]));
var_dump(md5(str_repeat('z', 40000)));
// no session to resume: the early data never goes out
var_dump(client($name, ['early_data' => 'lost']));
finish($pid);

echo "-- early data a server doesn't take\n";
[$name, $pid] = serve(['local_cert' => "$dir/server.pem", 'session_id_context' => 'compat-none', 'session_cache' => true], 2, $greet);
$session = null;
client($name, ['session_new_cb' => function ($stream, $s) use (&$session) {
    $session = $s;
}]);
var_dump(client($name, ['session_data' => $session, 'early_data' => 'hello']));
finish($pid);

echo "-- early data settings refused\n";
[$name, $pid] = serve(['local_cert' => "$dir/server.pem"], 1, $greet);
var_dump(client($name, ['early_data' => 42]));
finish($pid);
foreach ([-1, 4294967296] as $max) {
    try {
        stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => ['local_cert' => "$dir/server.pem", 'max_early_data' => $max]]));
        echo "no exception\n";
    } catch (ValueError $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}
try {
    stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => ['local_cert' => "$dir/server.pem", 'early_data_cb' => 'nope']]));
} catch (TypeError $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
}
