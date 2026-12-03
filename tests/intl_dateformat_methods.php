<?php
// IntlDateFormatter and IntlDatePatternGenerator: construction, formatting
// and parsing with numeric patterns, the datefmt_* forms and their errors
ini_set('intl.default_locale', 'en_US');
date_default_timezone_set('America/Sao_Paulo');

function show(callable $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}

$f = new IntlDateFormatter('en_US', IntlDateFormatter::NONE, IntlDateFormatter::NONE, 'UTC', IntlDateFormatter::GREGORIAN, 'yyyy-MM-dd HH:mm:ss');
var_dump($f->getPattern(), $f->getDateType(), $f->getTimeType(), $f->getCalendar(), $f->getTimeZoneId(), $f->isLenient());
var_dump($f->format(0), $f->format(1355011200), $f->format(1355011200.5), $f->format('86400'), datefmt_format($f, -86400));
var_dump($f->format(new DateTime('2012-03-04 05:06:07', new DateTimeZone('Asia/Tokyo'))));
$cal = IntlCalendar::createInstance('UTC');
$cal->setTime(1000000000000.0);
var_dump($f->format($cal));
var_dump($f->format(['tm_year' => 112, 'tm_mon' => 11, 'tm_mday' => 9, 'tm_hour' => 1, 'tm_min' => 2, 'tm_sec' => 3]));
var_dump($f->format([]), $f->format(['tm_year' => 'x']), intl_get_error_message());
var_dump($f->format('nope'), $f->getErrorMessage());
var_dump($f->format(new stdClass), $f->getErrorCode());

var_dump($f->setPattern("dd/MM/yy 'at' H:mm"), $f->getPattern(), $f->format(0));
var_dump($f->setTimeZone('Asia/Tokyo'), $f->getTimeZoneId(), $f->format(0));
var_dump(datefmt_set_timezone($f, new DateTimeZone('-03:00')), $f->getTimeZoneId(), $f->getTimeZone()->getID());
var_dump($f->setTimeZone(IntlTimeZone::createTimeZone('UTC')), $f->format(0));
var_dump($f->setLenient(false), $f->isLenient());

// parsing, with the position written back
$p = new IntlDateFormatter('en_US', IntlDateFormatter::NONE, IntlDateFormatter::NONE, 'UTC', null, 'yyyy-MM-dd');
var_dump($p->parse('2017-10-12'));
$pos = 0;
var_dump($p->parse('2017-10-12 trailing', $pos), $pos);
$pos = 3;
var_dump(datefmt_parse($p, 'xx 2001-02-03', $pos), $pos);
$pos = 100;
var_dump($p->parse('2001-02-03', $pos), $pos);
var_dump($p->parse('garbage'), $p->getErrorCode(), $p->getErrorMessage());
// fields the pattern lacks keep the calendar's current time, so these name
// every field
$t = new IntlDateFormatter('en_US', IntlDateFormatter::NONE, IntlDateFormatter::NONE, 'UTC', null, 'yyyy-MM-dd HH:mm:ss');
var_dump($t->localtime('2001-02-03 04:05:06', $lpos), $lpos);
var_dump(datefmt_localtime($t, 'bad'), intl_get_error_message());
var_dump($t->parseToCalendar('1999-12-31 23:59:58', $cpos), $cpos, $t->getCalendarObject()->get(IntlCalendar::FIELD_YEAR));
$bad = [];
show(fn() => $p->parse('2001-02-03', $bad));

// calendars
$g = new IntlDateFormatter('en_US', IntlDateFormatter::NONE, IntlDateFormatter::NONE, 'UTC', IntlDateFormatter::TRADITIONAL, 'yyyy');
var_dump($g->getCalendar(), $g->getCalendarObject()->getType());
$j = new IntlDateFormatter('ja_JP@calendar=japanese', IntlDateFormatter::NONE, IntlDateFormatter::NONE, 'UTC', IntlDateFormatter::TRADITIONAL, 'G y');
var_dump($j->getCalendarObject()->getType());
var_dump($g->setCalendar(IntlDateFormatter::GREGORIAN), $g->getCalendar(), $g->getTimeZoneId());
$c = IntlCalendar::createInstance('Asia/Tokyo');
var_dump($g->setCalendar($c), $g->getCalendar(), $g->getTimeZoneId());
var_dump($g->setCalendar(42), $g->getErrorMessage());
$pg = new IntlDateFormatter('en_US', IntlDateFormatter::NONE, IntlDateFormatter::NONE, 'UTC', IntlDateFormatter::PROLEPTIC_GREGORIAN, 'yyyy-MM-dd');
var_dump($pg->format(-15000000000), $pg->getCalendarObject()->getGregorianChange() < -1e300);
$cf = new IntlDateFormatter('en_US', IntlDateFormatter::NONE, IntlDateFormatter::NONE, null, $c, 'HH:mm');
var_dump($cf->getCalendar(), $cf->getTimeZoneId(), $cf->format(0));

// formatObject with patterns
$dt = new DateTime('2012-01-02 03:04:05', new DateTimeZone('Europe/Lisbon'));
var_dump(IntlDateFormatter::formatObject($dt, 'yyyy-MM-dd HH:mm:ss VV'));
var_dump(datefmt_format_object($cal, "yyyy.MM.dd 'T' HH", 'en_US'));
var_dump(IntlDateFormatter::formatObject($dt, ''), intl_get_error_message());
var_dump(IntlDateFormatter::formatObject($dt, [1]), intl_get_error_message());
var_dump(IntlDateFormatter::formatObject($dt, [99, 1]), intl_get_error_message());
var_dump(IntlDateFormatter::formatObject($dt, 99), intl_get_error_message());
var_dump(IntlDateFormatter::formatObject(new stdClass), intl_get_error_message());
show(fn() => IntlDateFormatter::formatObject(1));

// construction failures
show(fn() => new IntlDateFormatter('en_US', 99, 0));
show(fn() => new IntlDateFormatter('en_US', 0, 99));
show(fn() => new IntlDateFormatter('en_US', IntlDateFormatter::PATTERN, 0));
show(fn() => new IntlDateFormatter('xx_bogus', 0, 0));
show(fn() => new IntlDateFormatter(str_repeat('a', 200), 0, 0));
show(fn() => new IntlDateFormatter('en_US', 0, 0, 'No/Such_Zone'));
show(fn() => new IntlDateFormatter('en_US', 0, 0, null, 42));
show(fn() => new IntlDateFormatter('en_US', 0, 0, []));
show(fn() => IntlDateFormatter::create('en_US', 99, 0));
var_dump(intl_get_error_message());
show(fn() => datefmt_create('en_US', 0, 0, null, 42));
var_dump(intl_get_error_message());
$twice = new IntlDateFormatter('en_US', 0, 0, 'UTC');
show(fn() => $twice->__construct('en_US', 0, 0));

// unconstructed and cloned formatters
class MyFormatter extends IntlDateFormatter { function __construct() {} }
$u = new MyFormatter();
show(fn() => $u->format(0));
show(fn() => clone $u);
$clone = clone $f;
var_dump($clone->format(0), $clone->getPattern());

// pattern generators
$pgen = new IntlDatePatternGenerator('en_US');
var_dump($pgen->getBestPattern('yyyyMMdd'), IntlDatePatternGenerator::getSkeleton('dd/MM/yyyy HH:mm'), IntlDatePatternGenerator::getBaseSkeleton('dd/MM/yyyy'));
var_dump(get_class(IntlDatePatternGenerator::create()), get_class(clone $pgen));
var_dump($pgen->getBestPattern("\xff"), intl_get_error_message());
var_dump(IntlDatePatternGenerator::getSkeleton("\xff"), intl_get_error_message());
show(fn() => $pgen->__construct('en_US'));
show(fn() => IntlDatePatternGenerator::create(str_repeat('a', 200)));
var_dump(intl_get_error_message());
