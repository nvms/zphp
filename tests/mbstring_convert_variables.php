<?php
// mb_convert_variables: detection over many strings (the weighted demerits
// compound and wrap as php's uint64_t does), and objects, whose declared
// and dynamic properties convert in place

$a = array_fill(0, 500, "<blah>");
var_dump(mb_convert_variables("ASCII", ["UTF-8", "UTF-16"], $a), count($a));
$b = array_fill(0, 300, "日本語テキスト");
var_dump(mb_convert_variables("SJIS", "ASCII, EUC-JP, UTF-8, SJIS", $b), bin2hex($b[299]));

class Inner
{
    public string $name = "ÀÉÎ";
    protected $hidden = "ü";
    private array $list = ["ö", "ä"];
}
class Outer
{
    public $inner;
    public $n = 5;
    public function __construct()
    {
        $this->inner = new Inner();
    }
}
$o = new Outer();
$o->dynamic = "ñ";
var_dump(@mb_convert_variables("ISO-8859-1", "UTF-8", $o), $o);
$s = "€";
$arr = ["x" => "é", "y" => [1, "ç"]];
var_dump(mb_convert_variables("UTF-16BE", "UTF-8", $s, $arr), bin2hex($s), bin2hex($arr["x"]), bin2hex($arr["y"][1]));
