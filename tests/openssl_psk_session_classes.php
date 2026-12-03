<?php
// Openssl\Psk, Openssl\Session and Openssl\OpensslException without a
// connection: construction, validation, import and export, serialization

function show(callable $f): void
{
    try {
        $r = $f();
        var_dump($r);
    } catch (Throwable $e) {
        echo get_class($e), ": ", $e->getMessage(), "\n";
    }
}

echo "-- Psk\n";
var_dump(Openssl\Psk::MAX_PSK_LEN, Openssl\Psk::MAX_IDENTITY_LEN);
$psk = new Openssl\Psk("secret", "client-1");
var_dump($psk);
var_dump(new Openssl\Psk("k"));
show(fn () => new Openssl\Psk(""));
show(fn () => new Openssl\Psk(str_repeat("a", 257)));
show(fn () => new Openssl\Psk(str_repeat("a", 256), str_repeat("b", 129)));
show(fn () => strlen((new Openssl\Psk(str_repeat("a", 256), str_repeat("b", 128)))->identity));
show(fn () => new Openssl\Psk(42, 7));
show(fn () => new Openssl\Psk([]));
show(fn () => new Openssl\Psk());
show(function () use ($psk) { $psk->psk = "other"; });
show(function () use ($psk) { $psk->extra = 1; });
show(function () use ($psk) { $psk->__construct("again"); });
try {
    $psk->__construct("again", "id");
} catch (Error $e) {
    echo $e->getMessage(), " / ", $e->getPrevious()?->getMessage(), "\n";
}
var_dump($psk);
show(fn () => clone $psk);
show(fn () => unserialize(serialize($psk)));
show(fn () => serialize($psk));
var_dump($psk instanceof Openssl\Psk);
$r = new ReflectionClass(Openssl\Psk::class);
var_dump($r->isFinal(), $r->getConstants());
foreach ($r->getProperties() as $p) {
    echo $p->getName(), " ", $p->getType(), " ", $p->isReadOnly() ? "readonly" : "", "\n";
}

echo "-- OpensslException\n";
var_dump(get_parent_class(Openssl\OpensslException::class));
$e = new Openssl\OpensslException("m", 3);
var_dump($e->getMessage(), $e->getCode());

echo "-- Session\n";
show(fn () => new Openssl\Session());
show(fn () => Openssl\Session::import('invalid'));
show(fn () => Openssl\Session::import('invalid', OPENSSL_ENCODING_DER));
show(fn () => Openssl\Session::import('invalid', OPENSSL_ENCODING_SMIME));
show(fn () => Openssl\Session::import(''));
$r = new ReflectionClass(Openssl\Session::class);
var_dump($r->isFinal());
$blank = (new ReflectionClass(Openssl\Psk::class))->newInstanceWithoutConstructor();
var_dump($blank);
show(fn () => $blank->psk);
show(fn () => $r->newInstanceWithoutConstructor());
show(fn () => unserialize('O:15:"Openssl\Session":1:{s:3:"pem";s:4:"nope";}'));
show(fn () => unserialize('O:15:"Openssl\Session":1:{s:3:"pem";i:5;}'));
show(fn () => unserialize('O:15:"Openssl\Session":0:{}'));
show(fn () => unserialize('C:15:"Openssl\Session":0:{}'));
foreach ($r->getMethods() as $m) {
    echo $m->getName(), $m->isStatic() ? " static" : "", "\n";
}
echo "-- reflection\n";
foreach ([Openssl\Psk::class, Openssl\Session::class, Openssl\OpensslException::class] as $class) {
    var_dump((new ReflectionClass($class))->getExtensionName());
}
echo new ReflectionMethod(Openssl\Session::class, "export");
echo new ReflectionMethod(Openssl\Session::class, "import");
echo new ReflectionMethod(Openssl\Psk::class, "__construct");
var_dump(in_array("Openssl\\Session", get_declared_classes()));
