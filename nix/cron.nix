# Five-field cron to a systemd OnCalendar expression.
#
# Every field is expanded to an explicit list of numbers, so nothing relies on
# how systemd reads `*/n` or a range's start. Supported per field: `*`, `n`,
# `a-b`, `*/n`, `a-b/n` and comma lists of those, plus the @hourly, @daily,
# @weekly, @monthly and @yearly shorthands. Day-of-week takes 0 to 7 (0 and 7
# are Sunday), as cron does; names are not accepted.
#
# Cron fires when EITHER day-of-month or day-of-week matches if both are set;
# OnCalendar needs both. They mean different things, so setting both throws.
{ lib }:
let
  macros = {
    "@hourly" = "0 * * * *";
    "@daily" = "0 0 * * *";
    "@midnight" = "0 0 * * *";
    "@weekly" = "0 0 * * 0";
    "@monthly" = "0 0 1 * *";
    "@yearly" = "0 0 1 1 *";
    "@annually" = "0 0 1 1 *";
  };

  dayNames = [ "Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat" ];

  # One comma-separated item to the numbers it names.
  expandItem =
    what: lo: hi: item:
    let
      m = builtins.match "(\\*|[0-9]+(-[0-9]+)?)(/([0-9]+))?" item;
      base = builtins.elemAt m 0;
      stepText = builtins.elemAt m 3;
      step = if stepText == null then 1 else lib.toInt stepText;
      bounds = lib.splitString "-" base;
      start = if base == "*" then lo else lib.toInt (builtins.elemAt bounds 0);
      end =
        if base == "*" then
          hi
        else if builtins.length bounds == 2 then
          lib.toInt (builtins.elemAt bounds 1)
        else
          start;
    in
    if m == null then
      throw "cron ${what}: cannot read '${item}'"
    else if stepText != null && base != "*" && builtins.length bounds == 1 then
      throw "cron ${what}: '${item}' has a step but no range; write ${base}-${toString hi}/${stepText}"
    else if step < 1 then
      throw "cron ${what}: step in '${item}' must be at least 1"
    else if start < lo || end > hi || start > end then
      throw "cron ${what}: '${item}' is outside ${toString lo}-${toString hi}"
    else
      lib.filter (i: lib.mod (i - start) step == 0) (lib.range start end);

  # A whole field to a sorted list, or null for "any".
  expand =
    what: lo: hi: field:
    if field == "*" then
      null
    else
      lib.sort lib.lessThan (
        lib.unique (lib.concatMap (expandItem what lo hi) (lib.splitString "," field))
      );

  join = values: if values == null then "*" else lib.concatStringsSep "," (map toString values);
in
spec:
let
  fields = lib.splitString " " (lib.trim (macros.${spec} or spec));
  minute = expand "minute" 0 59 (builtins.elemAt fields 0);
  hour = expand "hour" 0 23 (builtins.elemAt fields 1);
  dom = expand "day-of-month" 1 31 (builtins.elemAt fields 2);
  month = expand "month" 1 12 (builtins.elemAt fields 3);
  # 7 is Sunday too.
  dowRaw = expand "day-of-week" 0 7 (builtins.elemAt fields 4);
  dow = if dowRaw == null then null else lib.unique (lib.sort lib.lessThan (map (d: lib.mod d 7) dowRaw));
  dowAll = dow != null && builtins.length dow == 7;
in
if builtins.length fields != 5 then
  throw "cron '${spec}' needs five fields: minute hour day-of-month month day-of-week"
else if dom != null && dow != null && !dowAll then
  throw "cron '${spec}' restricts both day-of-month and day-of-week; cron ORs them and OnCalendar ANDs them, so pick one"
else
  lib.concatStringsSep " " (
    lib.optional (dow != null && !dowAll) (lib.concatStringsSep "," (map (d: builtins.elemAt dayNames d) dow))
    ++ [
      "*-${join month}-${join dom}"
      "${join hour}:${join minute}:00"
    ]
  )
