<?php
// TLS session resumption: a client keeps the Openssl\Session session_new_cb
// hands it and resumes with session_data; a server caches sessions itself
// (session_cache) or in php (session_new_cb and session_get_cb). servers
// run in a forked child and report through a socket pair
$dir = __DIR__ . '/fixtures/tls';
set_error_handler(function (int $level, string $message) {
    echo "warning: ", preg_replace(['/:\d+\b/', '/ in \S+ on line \d+/'], [':PORT', ''], $message), "\n";
    return true;
});

// a forked server answering $conns connections; what $report returns
// comes back to the parent
function serve(array $ssl, int $conns, ?callable $report = null): array
{
    [$mine, $theirs] = stream_socket_pair(STREAM_PF_UNIX, STREAM_SOCK_STREAM, STREAM_IPPROTO_IP);
    try {
        $server = stream_socket_server('tls://127.0.0.1:0', $errno, $errstr, STREAM_SERVER_BIND | STREAM_SERVER_LISTEN, stream_context_create(['ssl' => $ssl]));
    } catch (Throwable $e) {
        echo "server: ", get_class($e), ": ", $e->getMessage(), "\n";
        return [null, null, null];
    }
    $name = stream_socket_get_name($server, false);
    $pid = pcntl_fork();
    if ($pid === 0) {
        set_error_handler(fn () => true);
        fclose($mine);
        for ($i = 0; $i < $conns; $i++) {
            $conn = @stream_socket_accept($server, 10);
            if ($conn) {
                fwrite($conn, "hello " . ($i + 1) . "\n");
                // the client's close comes first: no reset for unread data
                fread($conn, 10);
                fclose($conn);
            }
        }
        fwrite($theirs, $report ? $report() : "");
        exit(0);
    }
    fclose($theirs);
    fclose($server);
    return [$name, $pid, $mine];
}

function finish(?int $pid, $pipe): string
{
    if ($pid === null) return "";
    $report = stream_get_contents($pipe);
    pcntl_waitpid($pid, $status);
    return $report;
}

// a connection's greeting, whether it resumed, and the sessions it was handed
function connect(string $name, array $ssl, ?array &$sessions = null): mixed
{
    $sessions = [];
    $ssl += ['verify_peer' => false, 'verify_peer_name' => false];
    $ssl['session_new_cb'] ??= function ($stream, $session) use (&$sessions) {
        $sessions[] = [is_resource($stream), $session];
    };
    $client = stream_socket_client("tls://$name", $errno, $errstr, 5, STREAM_CLIENT_CONNECT, stream_context_create(['ssl' => $ssl]));
    if (!$client) return false;
    $line = trim(fgets($client));
    $meta = stream_get_meta_data($client);
    fclose($client);
    return [$line, $meta['crypto']['protocol'], $meta['crypto']['session_reused']];
}

foreach ([STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT => 'TLSv1.2', STREAM_CRYPTO_METHOD_TLSv1_3_CLIENT => 'TLSv1.3'] as $method => $label) {
    echo "-- a client resuming over $label with openssl's server cache\n";
    [$name, $pid, $pipe] = serve(['local_cert' => "$dir/server.pem", 'session_id_context' => 'compat', 'session_cache' => true], 2);
    var_dump(connect($name, ['crypto_method' => $method], $sessions));
    var_dump(count($sessions) > 0, $sessions[0][0]);
    $session = end($sessions)[1];
    var_dump($session instanceof Openssl\Session, $session->isResumable(), $session->getProtocol(), is_string($session->getCipher()));
    var_dump(is_int($session->getTimeout()), $session->getCreatedAt() > 0, $session->hasTicket(), is_int($session->getTicketLifetimeHint()));
    var_dump(strlen($session->id) === ($method === STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT ? 32 : strlen($session->id)));
    $pem = $session->export();
    var_dump(str_starts_with($pem, "-----BEGIN SSL SESSION PARAMETERS-----\n"));
    $der = $session->export(OPENSSL_ENCODING_DER);
    $copy = Openssl\Session::import($der, OPENSSL_ENCODING_DER);
    var_dump($copy->id === $session->id, Openssl\Session::import($pem)->export() === $pem);
    $restored = unserialize(serialize($session));
    var_dump(get_class($restored), $restored->id === $session->id, $restored->export() === $pem);
    try {
        $restored->__unserialize($session->__serialize());
    } catch (Error $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
    try {
        clone $session;
    } catch (Error $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
    var_dump(connect($name, ['crypto_method' => $method, 'session_data' => $restored]));
    finish($pid, $pipe);
}

echo "-- a server keeping sessions in php\n";
$store = [];
$events = [];
[$name, $pid, $pipe] = serve([
    'local_cert' => "$dir/server.pem",
    'session_id_context' => 'compat',
    'session_new_cb' => function ($stream, $session) use (&$store, &$events) {
        $events[] = 'new';
        $store[bin2hex($session->id)] = $session;
    },
    'session_get_cb' => function ($stream, $id) use (&$store, &$events) {
        $events[] = 'get';
        return $store[bin2hex($id)] ?? null;
    },
    'session_remove_cb' => function ($stream, $id) use (&$events) {
        $events[] = 'remove';
    },
], 2, function () use (&$events, &$store) {
    return implode(',', array_unique($events)) . ' ' . (count($store) > 0 ? 'stored' : 'empty');
});
foreach ([STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT, STREAM_CRYPTO_METHOD_TLSv1_3_CLIENT] as $method) {
    var_dump(connect($name, ['crypto_method' => $method], $sessions));
    var_dump(connect($name, ['crypto_method' => $method, 'session_data' => end($sessions)[1]]));
    if ($method === STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT) {
        var_dump(finish($pid, $pipe));
        [$name, $pid, $pipe] = serve([
            'local_cert' => "$dir/server.pem",
            'session_id_context' => 'compat',
            'session_new_cb' => function ($stream, $session) use (&$store) {
                $store[bin2hex($session->id)] = $session;
            },
            'session_get_cb' => function ($stream, $id) use (&$store) {
                return $store[bin2hex($id)] ?? null;
            },
        ], 2, function () use (&$store) {
            return count($store) > 0 ? 'stored' : 'empty';
        });
    }
}
var_dump(finish($pid, $pipe));

echo "-- a server without a cache\n";
[$name, $pid, $pipe] = serve(['local_cert' => "$dir/server.pem", 'session_cache' => false], 2);
var_dump(connect($name, ['crypto_method' => STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT], $sessions));
var_dump(connect($name, ['crypto_method' => STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT, 'session_data' => end($sessions)[1]]));
finish($pid, $pipe);

echo "-- a server's settings it refuses\n";
foreach ([
    ['session_get_cb' => fn () => null],
    ['session_new_cb' => fn () => null],
    ['session_get_cb' => fn () => null, 'session_new_cb' => fn () => null, 'session_id_context' => 'x', 'no_ticket' => false],
    ['session_cache' => true],
    ['session_cache' => true, 'session_id_context' => 'x', 'session_cache_size' => 0],
    ['session_cache' => true, 'session_id_context' => 'x', 'session_timeout' => -1],
    ['session_cache' => true, 'session_id_context' => ''],
    ['session_cache' => true, 'session_id_context' => 5],
    ['session_get_cb' => 'no_such_function', 'session_new_cb' => fn () => null],
    ['session_get_cb' => fn () => null, 'session_new_cb' => [new stdClass, 'nope'], 'session_id_context' => 'x'],
    ['session_cache' => true, 'session_id_context' => 'x', 'session_remove_cb' => 42],
] as $ssl) {
    [$name, $pid, $pipe] = serve($ssl + ['local_cert' => "$dir/server.pem"], 0);
    finish($pid, $pipe);
}

echo "-- a client's settings it refuses\n";
[$name, $pid, $pipe] = serve(['local_cert' => "$dir/server.pem"], 4);
foreach ([
    ['session_data' => 'not a session'],
    ['session_data' => new stdClass],
    ['session_new_cb' => 'no_such_function'],
] as $ssl) {
    try {
        var_dump(connect($name, $ssl));
    } catch (Throwable $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}
// a null session is a full handshake
var_dump(connect($name, ['session_data' => null]));
finish($pid, $pipe);

echo "-- a callback that throws\n";
[$name, $pid, $pipe] = serve(['local_cert' => "$dir/server.pem"], 1);
try {
    var_dump(connect($name, ['crypto_method' => STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT, 'session_new_cb' => function () {
        throw new RuntimeException('from the callback');
    }]));
} catch (RuntimeException $e) {
    echo get_class($e), ": ", $e->getMessage(), "\n";
    // its trace holds the callback's stream argument, which stays open
    // until the exception goes
    var_dump(is_resource($e->getTrace()[0]['args'][0] ?? null));
    unset($e);
}
finish($pid, $pipe);

echo "-- a persistent stream takes no callbacks\n";
[$name, $pid, $pipe] = serve(['local_cert' => "$dir/server.pem"], 2);
var_dump(@stream_socket_client("tls://$name", $errno, $errstr, 5, STREAM_CLIENT_CONNECT | STREAM_CLIENT_PERSISTENT, stream_context_create(['ssl' => [
    'verify_peer' => false,
    'session_new_cb' => fn () => null,
]])));
// the server's accept goes on to its timeout otherwise
$client = stream_socket_client("tls://$name", $errno, $errstr, 5, STREAM_CLIENT_CONNECT, stream_context_create(['ssl' => ['verify_peer' => false]]));
fgets($client);
fclose($client);
finish($pid, $pipe);
