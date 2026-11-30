<?php
// pids and signal numbers outside their C types are refused, never narrowed:
// a narrowed PHP_INT_MAX is -1, and kill(-1, ...) reaches every process the
// user owns. signal 0 delivers nothing, so a regression here signals nobody
function attempt(callable $f): void
{
    try {
        var_dump($f());
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
}
attempt(fn () => posix_kill(PHP_INT_MAX, 0));
attempt(fn () => posix_kill(PHP_INT_MIN, 0));
attempt(fn () => posix_kill(2147483648, 0));
attempt(fn () => posix_kill(posix_getpid(), 0));
attempt(fn () => posix_setpgid(-1, 0));
attempt(fn () => posix_setpgid(0, PHP_INT_MAX));
attempt(fn () => pcntl_signal(0, SIG_DFL));
attempt(fn () => pcntl_signal(65, SIG_DFL));
attempt(fn () => pcntl_signal(64, SIG_DFL));
attempt(fn () => pcntl_signal_get_handler(-3));
attempt(fn () => pcntl_signal_get_handler(65));
attempt(fn () => pcntl_signal_get_handler(64));
