<?php
// IntlTimeZone: methods, their intltz_* forms, conversions with
// DateTimeZone, comparison and the debug view
ini_set('intl.default_locale', 'en_US');
date_default_timezone_set('UTC');

function show(callable $f) {
    try {
        var_dump($f());
    } catch (Throwable $e) {
        echo get_class($e), ': ', $e->getMessage(), "\n";
    }
}

$ny = IntlTimeZone::createTimeZone('America/New_York');
var_dump($ny->getID(), $ny->getRawOffset(), $ny->useDaylightTime(), $ny->getDSTSavings());
var_dump($ny->getOffset(1341100800000.0, false, $raw, $dst), $raw, $dst); // 2012-07-01
var_dump(intltz_get_offset($ny, 1325376000000.0, true, $raw, $dst), $raw, $dst); // 2012-01-01
var_dump(intltz_get_id($ny), intltz_get_raw_offset($ny), intltz_use_daylight_time($ny));

$tokyo = intltz_create_time_zone('Asia/Tokyo');
var_dump($tokyo->getRawOffset(), $tokyo->useDaylightTime(), $tokyo->getDSTSavings());
var_dump($ny->hasSameRules($tokyo), $ny->hasSameRules(IntlTimeZone::createTimeZone('America/New_York')));

// an id ICU doesn't know becomes the unknown zone
var_dump(IntlTimeZone::createTimeZone('No/Such_Zone')->getID());
var_dump(IntlTimeZone::getGMT()->getID(), intltz_get_gmt()->getRawOffset(), IntlTimeZone::getUnknown()->getID());
var_dump(IntlTimeZone::createDefault() instanceof IntlTimeZone);

var_dump(IntlTimeZone::getCanonicalID('Asia/Calcutta', $isSystem), $isSystem);
var_dump(intltz_get_canonical_id('GMT+01:30', $isSystem), $isSystem);
var_dump(IntlTimeZone::getCanonicalID('No/Such_Zone'), intl_get_error_message());
var_dump(IntlTimeZone::getRegion('Europe/Lisbon'), intltz_get_region('America/Sao_Paulo'));
var_dump(IntlTimeZone::countEquivalentIDs('No/Such_Zone'));
var_dump(IntlTimeZone::getEquivalentID('Europe/Lisbon', 999));
var_dump(IntlTimeZone::getWindowsID('Europe/Lisbon'), IntlTimeZone::getIDForWindowsID('GMT Standard Time', 'PT'));
var_dump(IntlTimeZone::getWindowsID('No/Such_Zone'), intl_get_error_message());
var_dump(is_string(IntlTimeZone::getTZDataVersion()));

// DateTimeZone conversions
var_dump(IntlTimeZone::fromDateTimeZone(new DateTimeZone('Europe/Lisbon'))->getID());
var_dump(intltz_from_date_time_zone(new DateTimeZone('+05:30'))->getID());
var_dump(IntlTimeZone::fromDateTimeZone(new DateTimeZone('-03:00'))->getID());
var_dump(IntlTimeZone::fromDateTimeZone(new DateTimeZone('EST'))->getID());
var_dump($ny->toDateTimeZone());
var_dump(IntlTimeZone::createTimeZone('GMT+05:30')->toDateTimeZone());
var_dump(intltz_to_date_time_zone(IntlTimeZone::createTimeZone('Etc/GMT-3'))->getName());

// equality compares the zones
var_dump($ny == IntlTimeZone::createTimeZone('America/New_York'), $ny == $tokyo, $ny != $tokyo);
$copy = clone $ny;
var_dump($copy == $ny, $copy->getID());

// the debug view, without the current offset
var_dump(IntlTimeZone::createTimeZone('Asia/Tokyo'));
print_r(IntlTimeZone::getGMT());

// enumerations
$e = IntlTimeZone::createTimeZoneIDEnumeration(IntlTimeZone::TYPE_CANONICAL, 'PT');
var_dump(get_class($e));
foreach ($e as $k => $id) echo $k, ' ', $id, "\n";
var_dump($e->valid(), $e->current(), $e->key());
$e->rewind();
var_dump($e->valid(), $e->current(), $e->key());
$e->next();
var_dump($e->current(), $e->key());
var_dump(iterator_to_array(intltz_create_time_zone_id_enumeration(IntlTimeZone::TYPE_CANONICAL_LOCATION, 'JP', 32400000)));
var_dump(in_array('Europe/Lisbon', iterator_to_array(IntlTimeZone::createEnumeration('PT'))));
var_dump(in_array('Asia/Tokyo', iterator_to_array(IntlTimeZone::createEnumeration(32400000))));
show(fn() => IntlTimeZone::createTimeZoneIDEnumeration(42));
show(fn() => IntlTimeZone::createTimeZoneIDEnumeration(IntlTimeZone::TYPE_ANY, null, PHP_INT_MAX));
show(fn() => IntlTimeZone::createEnumeration(PHP_INT_MAX));
show(fn() => clone $e);

// argument checks and unconstructed objects
show(fn() => intltz_get_id(1));
show(fn() => $ny->getDisplayName(false, 0));
show(fn() => IntlTimeZone::getEquivalentID('UTC', PHP_INT_MAX));
show(fn() => new IntlTimeZone());
class MyZone extends IntlTimeZone { function __construct() {} }
$u = new MyZone();
show(fn() => $u->getID());
show(fn() => clone $u);
show(fn() => $u == $ny);
var_dump($ny->hasSameRules($u), $ny->getErrorMessage());
print_r($u);
