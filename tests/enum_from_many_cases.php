<?php
// from() and tryFrom() on a backed enum with many cases look the value up
// in the enum's backed table (zend_enum_get_case_by_value) instead of
// scanning the cases (about 5 seconds for these on a debug build)
$n = 4000;
$file = sys_get_temp_dir() . '/zphp_enum_from_many_cases.php';
$body = "<?php\nenum Num: int {\n";
for ($i = 0; $i < $n; $i++) $body .= "    case C$i = " . ($i * 3 - 7) . ";\n";
$body .= "}\nenum Word: string {\n";
for ($i = 0; $i < $n; $i++) $body .= "    case W$i = 'w$i';\n";
$body .= "}\n";
file_put_contents($file, $body);
include $file;
unlink($file);
$start = microtime(true);
$sum = 0;
for ($i = 0; $i < $n; $i++) $sum += Num::from($i * 3 - 7)->value;
$hits = 0;
for ($i = 0; $i < 2 * $n; $i++) $hits += Num::tryFrom($i) === null ? 0 : 1;
$names = '';
for ($i = 0; $i < $n; $i += 997) $names .= Word::from("w$i")->name . ' ';
for ($i = 0; $i < $n; $i++) Word::tryFrom("w$i") ?? throw new Error("missing w$i");
$elapsed = microtime(true) - $start;
echo $sum, " ", $hits, " ", $names, "\n";
var_dump(Num::tryFrom(-6), Num::tryFrom(-7), Num::from("2"), Word::tryFrom("w4000"), Word::from("w0"));
try { Num::from(1); } catch (ValueError $e) { echo $e->getMessage(), "\n"; }
try { Word::from("nope"); } catch (ValueError $e) { echo $e->getMessage(), "\n"; }
echo $elapsed < 1.5 ? "fast\n" : "slow: $elapsed\n";

// the table check still reports a duplicate value at first use
enum Dup: int { case A = 1; case B = 2; case C = 1; }
try { Dup::from(2); } catch (Error $e) { echo get_class($e), ": ", $e->getMessage(), "\n"; }
try { Dup::tryFrom(1); } catch (Error $e) { echo get_class($e), ": ", $e->getMessage(), "\n"; }
const SEVEN = 7;
enum Late: int { case X = SEVEN * 2; case Y = SEVEN; }
var_dump(Late::from(7), Late::tryFrom(14)->name, Late::tryFrom(1));
