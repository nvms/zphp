<?php
// a call spread over lines reports its warnings and exceptions on the line
// it starts on, with named or spread arguments too, and `new` likewise
set_error_handler(function (int $level, string $message, string $file, int $line) {
    echo "line $line: $message\n";
    return true;
});

var_dump(file_get_contents(
    '/nonexistent/a',
    false,
));
var_dump(file_get_contents(
    filename: '/nonexistent/b',
    use_include_path: false,
));
var_dump(\file_get_contents(
    ...['/nonexistent/c'],
));
$f = 'file_get_contents';
var_dump($f(
    filename: '/nonexistent/d',
));

class A
{
    public function m($a, $b = 1) { return file_get_contents($a); }
    public static function s($a) { return file_get_contents($a); }
}
$o = new A();
var_dump($o->m(
    b: 2,
    a: '/nonexistent/e',
));
var_dump(A::s(
    a: '/nonexistent/f',
));

foreach ([
    fn () => new ArrayObject(
        1,
        5,
    ),
    fn () => new ArrayObject(
        flags: 1,
        array: 5,
    ),
    fn () => new ArrayObject(
        ...[5],
    ),
] as $make) {
    try {
        $make();
    } catch (TypeError $e) {
        echo "line {$e->getLine()}: {$e->getMessage()}\n";
    }
}
$class = 'ArrayObject';
try {
    new $class(
        array: 5,
    );
} catch (TypeError $e) {
    echo "line {$e->getLine()}: {$e->getMessage()}\n";
}
