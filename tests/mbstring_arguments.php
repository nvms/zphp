<?php
// mbstring's argument handling: the MB_CASE_* constants, Stringable objects
// for array|string parameters, names cut at a NUL byte in messages, and
// arrays whose converted keys collide

foreach (['MB_CASE_UPPER', 'MB_CASE_LOWER', 'MB_CASE_TITLE', 'MB_CASE_FOLD', 'MB_CASE_UPPER_SIMPLE', 'MB_CASE_LOWER_SIMPLE', 'MB_CASE_TITLE_SIMPLE', 'MB_CASE_FOLD_SIMPLE'] as $c) {
    echo $c, '=', constant($c), ' ', mb_convert_case("ǆß ﬀİ", constant($c)), "\n";
}

class Name
{
    public function __construct(private string $s) {}
    public function __toString(): string
    {
        return $this->s;
    }
}
var_dump(mb_check_encoding(new Name("caf\xc3\xa9"), 'UTF-8'), mb_check_encoding(new Name("\xff"), 'UTF-8'));
var_dump(mb_convert_encoding(new Name("caf\xe9"), 'UTF-8', new Name('ISO-8859-1')));
var_dump(mb_detect_encoding("abc", new Name('UTF-8,ASCII')), mb_detect_order(new Name('UTF-8, ASCII')), mb_detect_order());

foreach (["UTF-8\0 extra", "binary\0", "nope"] as $bad) {
    try {
        mb_convert_encoding("x", "UTF-8", $bad);
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
    try {
        mb_detect_encoding("x", "ASCII, $bad");
    } catch (ValueError $e) {
        echo $e->getMessage(), "\n";
    }
    var_dump(ini_set('mbstring.detect_order', $bad));
}
var_dump(ini_get('mbstring.detect_order'), mb_detect_order());

// converted keys that collide keep the first entry
var_dump(mb_convert_encoding(["\xe9" => 1, "\xc3\xa9" => 2, 3 => ["\xe9" => "\xe9"], "n" => null], 'UTF-8', 'ISO-8859-1'));
var_dump(@mb_convert_encoding(["a" => "\x80\x81", "b" => "ok"], 'UTF-8', 'ASCII,SJIS'));
var_dump(mb_convert_encoding(1234, "UTF-16BE", "UTF-8"), mb_convert_encoding(1.5, "UTF-8"), mb_convert_encoding(true, "UTF-8"), mb_check_encoding(12, "ASCII"), mb_detect_encoding("abc", 0));
foreach (["mb_convert_kana", "mb_encode_mimeheader", "mb_decode_mimeheader", "mb_output_handler", "mb_send_mail"] as $f) { $r = new ReflectionFunction($f); echo $f, " ", $r->getExtensionName(), " ", $r->getNumberOfParameters(), " ", $r->getNumberOfRequiredParameters(), " ", implode(",", array_map(fn($p) => $p->getName() . ($p->isOptional() ? "=" . var_export($p->getDefaultValue(), true) : ""), $r->getParameters())), "
"; }
