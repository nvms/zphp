<?php
// IntlCalendar and IntlGregorianCalendar: methods, their intlcal_* forms,
// argument checks and the debug view, at fixed instants in fixed zones
ini_set('intl.default_locale', 'en_US');
date_default_timezone_set('Europe/Lisbon');

function show(callable $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}

$c = IntlCalendar::createInstance('UTC', 'en_US');
var_dump(get_class($c), $c->getType(), $c->getTimeZone()->getID());
$c->setTime(1355011200000.0); // 2012-12-09 00:00 UTC
var_dump($c->getTime(), $c->get(IntlCalendar::FIELD_YEAR), intlcal_get($c, IntlCalendar::FIELD_MONTH), $c->get(IntlCalendar::FIELD_DAY_OF_WEEK));
var_dump($c->getActualMaximum(IntlCalendar::FIELD_DAY_OF_MONTH), $c->getActualMinimum(IntlCalendar::FIELD_DAY_OF_MONTH));
var_dump($c->getMaximum(IntlCalendar::FIELD_MONTH), $c->getLeastMaximum(IntlCalendar::FIELD_DAY_OF_MONTH), $c->getGreatestMinimum(IntlCalendar::FIELD_DAY_OF_MONTH), $c->getMinimum(IntlCalendar::FIELD_YEAR));
var_dump($c->isWeekend(), $c->getFirstDayOfWeek(), $c->getMinimalDaysInFirstWeek(), $c->getDayOfWeekType(IntlCalendar::DOW_SUNDAY));
var_dump($c->getWeekendTransition(IntlCalendar::DOW_SUNDAY), $c->inDaylightTime(), $c->isLenient(), $c->isSet(IntlCalendar::FIELD_YEAR));
var_dump($c->getLocale(ULOC_VALID_LOCALE), $c->getRepeatedWallTimeOption(), $c->getSkippedWallTimeOption());

var_dump($c->add(IntlCalendar::FIELD_DAY_OF_MONTH, 30), $c->getTime());
var_dump($c->roll(IntlCalendar::FIELD_MONTH, 2), $c->get(IntlCalendar::FIELD_MONTH), $c->get(IntlCalendar::FIELD_YEAR));
var_dump($c->set(IntlCalendar::FIELD_HOUR_OF_DAY, 15), $c->get(IntlCalendar::FIELD_HOUR_OF_DAY));
$c->setDate(2020, 1, 29);
$c->setDateTime(2020, 1, 29, 10, 20);
var_dump($c->getTime());
$c->setDateTime(2020, 1, 29, 10, 20, 30);
var_dump($c->getTime(), $c->fieldDifference(1600000000000.0, IntlCalendar::FIELD_MONTH), $c->getTime());
var_dump($c->clear(IntlCalendar::FIELD_MINUTE), $c->isSet(IntlCalendar::FIELD_MINUTE), $c->clear(), $c->getTime());
var_dump($c->setFirstDayOfWeek(IntlCalendar::DOW_MONDAY), $c->getFirstDayOfWeek(), $c->setMinimalDaysInFirstWeek(4), $c->getMinimalDaysInFirstWeek());
var_dump($c->setLenient(false), $c->isLenient(), $c->setRepeatedWallTimeOption(IntlCalendar::WALLTIME_LAST), $c->setSkippedWallTimeOption(IntlCalendar::WALLTIME_NEXT_VALID));
var_dump($c->isWeekend(1355011200000.0));

$a = IntlCalendar::createInstance('UTC');
$a->setTime(1000.0);
$b = clone $a;
var_dump($a->equals($b), $a->isEquivalentTo($b), $a->before($b), $b->after($a));
$b->add(IntlCalendar::FIELD_SECOND, 1);
var_dump($a->equals($b), intlcal_before($a, $b), intlcal_after($a, $b));

// the debug view
$d = IntlCalendar::createInstance('UTC', 'en_US');
$d->setTime(0.0);
var_dump($d);
print_r($d);

// time zones as strings, IntlTimeZone and DateTimeZone objects
$z = IntlCalendar::createInstance(new DateTimeZone('America/New_York'));
var_dump($z->getTimeZone()->getID());
$z->setTimeZone(IntlTimeZone::createTimeZone('Asia/Tokyo'));
var_dump($z->getTimeZone()->getID(), $z->setTimeZone(null), $z->getTimeZone()->getID());
var_dump(intlcal_set_time_zone($z, 'Europe/Paris'), $z->getTimeZone()->getID());
var_dump(IntlCalendar::createInstance(new DateTimeZone('+05:30'))->getTimeZone()->getID());
show(fn() => IntlCalendar::createInstance('No/Such_Zone'));

// DateTime round trips
$dt = new DateTime('2012-03-04 05:06:07', new DateTimeZone('America/Sao_Paulo'));
$fc = IntlCalendar::fromDateTime($dt);
var_dump(get_class($fc), $fc->getTime(), $fc->getTimeZone()->getID());
$back = $fc->toDateTime();
var_dump($back->format('Y-m-d H:i:s e'));
var_dump(intlcal_from_date_time('2000-01-01 00:00:00 UTC')->getTime());
show(fn() => IntlCalendar::fromDateTime('not a date'));

// argument checks
show(fn() => $c->get(-1));
show(fn() => intlcal_get($c, 99));
show(fn() => intlcal_get(1, 1));
show(fn() => $c->add(IntlCalendar::FIELD_YEAR, PHP_INT_MAX));
show(fn() => $c->getDayOfWeekType(8));
show(fn() => $c->getLocale(5));
show(fn() => intlcal_get_locale($c, 5));
show(fn() => $c->setMinimalDaysInFirstWeek(0));
show(fn() => $c->setRepeatedWallTimeOption(2));
show(fn() => $c->setSkippedWallTimeOption(5));
show(fn() => $c->set(1, 2, 3, 4));
show(fn() => $c->set(-1, 2));
show(fn() => $c->setDate(PHP_INT_MAX, 1, 1));
show(fn() => $c->equals(new stdClass));
show(fn() => $c->roll(IntlCalendar::FIELD_YEAR, PHP_INT_MAX));

// gregorian calendars
$g = new IntlGregorianCalendar('UTC', 'en_US');
var_dump(get_class($g), $g->isLeapYear(2000), $g->isLeapYear(1900), $g->getGregorianChange());
var_dump($g->setGregorianChange(0.0), $g->getGregorianChange());
$g2 = IntlGregorianCalendar::createFromDate(2012, 1, 29);
var_dump($g2->getTimeZone()->getID(), $g2->get(IntlCalendar::FIELD_DAY_OF_MONTH), $g2->getTime());
$g3 = IntlGregorianCalendar::createFromDateTime(2012, 1, 29, 10, 20, 30);
var_dump($g3->getTime());
show(fn() => IntlGregorianCalendar::createFromDate(PHP_INT_MAX, 1, 1));
show(fn() => $g->isLeapYear(PHP_INT_MAX));
show(fn() => intlgregcal_is_leap_year($g, PHP_INT_MAX));
show(fn() => new IntlGregorianCalendar(1, 2, 3, 4));
var_dump(IntlCalendar::createInstance('UTC', '@calendar=japanese')->getType());
show(fn() => new IntlCalendar());

// unconstructed objects
class MyCal extends IntlGregorianCalendar { function __construct() {} }
$u = new MyCal();
show(fn() => $u->getTime());
show(fn() => clone $u);
var_dump($u->getErrorCode(), $u->getErrorMessage());
var_dump($u);
