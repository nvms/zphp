<?php
// UConverter, ported from php's converter/converter.cpp

var_dump(UConverter::UTF8, UConverter::LATIN_1, UConverter::REASON_CLONE, UConverter::IMAP_MAILBOX);
$c = new UConverter('utf-8', 'latin1');
var_dump($c->getSourceEncoding(), $c->getDestinationEncoding(), $c->getSourceType() === UConverter::LATIN_1, $c->getDestinationType() === UConverter::UTF8);
var_dump(bin2hex($c->convert("caf\xe9")), bin2hex($c->convert("caf\xc3\xa9", true)));
var_dump($c->getSubstChars(), $c->setSubstChars('?'), $c->getSubstChars());
var_dump($c->setSourceEncoding('nonexistent'), $c->getErrorCode(), $c->getErrorMessage());
var_dump(intl_get_error_message());
var_dump($c->setDestinationEncoding('utf-16be'), bin2hex($c->convert("ab")));

var_dump(UConverter::transcode("caf\xe9", 'utf-8', 'latin1'));
var_dump(UConverter::transcode("caf\xc3\xa9", 'ascii', 'utf-8', ['to_subst' => '*']));
var_dump(UConverter::transcode("x", 'ascii', 'utf-8', ['to_subst' => str_repeat('a', 128)]), intl_get_error_message());
var_dump(UConverter::transcode("x", 'no such', 'utf-8'), intl_get_error_message());
var_dump(UConverter::reasonText(UConverter::REASON_ILLEGAL));
try {
    UConverter::reasonText(42);
} catch (ValueError $e) {
    echo $e->getMessage(), "\n";
}
var_dump(in_array('UTF-8', UConverter::getAvailable()), UConverter::getAliases('latin1')[0], in_array('IANA', UConverter::getStandards()));
var_dump(UConverter::getAliases('no such encoding'), intl_get_error_message());

try {
    new UConverter('bogus-encoding');
} catch (IntlException $e) {
    echo get_class($e), ': ', $e->getMessage(), "\n";
}
$d = new UConverter();
var_dump($d->getSourceEncoding(), $d->getDestinationEncoding());

// a subclass's callbacks see each reset, error and close
class Tracing extends UConverter
{
    public array $log = [];

    public function toUCallback($reason, $source, $codeUnits, &$error): string|int|array|null
    {
        $this->log[] = 'to ' . UConverter::reasonText($reason) . ' ' . bin2hex($codeUnits);
        if ($reason === UConverter::REASON_ILLEGAL) {
            $error = U_ZERO_ERROR;
            return [0x263a, 'x', null];
        }
        return parent::toUCallback($reason, $source, $codeUnits, $error);
    }

    public function fromUCallback($reason, $source, $codePoint, &$error): string|int|array|null
    {
        $this->log[] = 'from ' . UConverter::reasonText($reason) . ' ' . implode(',', $source) . ' ' . $codePoint;
        if ($reason === UConverter::REASON_UNASSIGNED) {
            $error = U_ZERO_ERROR;
            return sprintf('&#%d;', $codePoint);
        }
        return null;
    }
}
$t = new Tracing('ascii', 'utf-8');
var_dump($t->convert("a\xffb\u{263a}c"));
print_r($t->log);
$t->log = [];
$t2 = clone $t;
var_dump($t2->convert("\u{e9}"), $t2->log, $t->log);

class Plain extends UConverter {}
$p = new Plain('ascii', 'utf-8');
var_dump($p->convert("\u{e9}x"));

class Thrower extends UConverter
{
    public function fromUCallback($reason, $source, $codePoint, &$error): string|int|array|null
    {
        if ($reason === UConverter::REASON_UNASSIGNED) throw new RuntimeException("no $codePoint");
        return null;
    }
}
$th = new Thrower('ascii', 'utf-8');
try {
    $th->convert("\u{e9}\u{e8}");
} catch (RuntimeException $e) {
    echo $e->getMessage(), "\n";
}

class Bad extends UConverter
{
    public function toUCallback($reason, $source, $codeUnits, &$error): string|int|array|null
    {
        if ($reason !== UConverter::REASON_ILLEGAL) return null;
        $error = U_ZERO_ERROR;
        return 0x110000;
    }
}
$b = new Bad('utf-8', 'utf-8');
var_dump($b->convert("a\xffb"), $b->getErrorMessage());

class Closing extends UConverter
{
    public function toUCallback($reason, $source, $codeUnits, &$error): string|int|array|null
    {
        echo 'to ', UConverter::reasonText($reason), "\n";
        return null;
    }
}
$cl = new Closing('ascii', 'utf-8');
unset($cl);
echo "done\n";
