# Closed over the flake's own outputs so the defaults resolve for whatever
# system the host is.
{ self, duckweb }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.timeline;
  system = pkgs.stdenv.hostPlatform.system;
  site = self.packages.${system};
  duckwebPkgs = duckweb.packages.${system};

  sqlStr = v: "'${lib.replaceStrings [ "'" ] [ "''" ] (toString v)}'";

  garminDb =
    if cfg.garmin.enable then
      "${cfg.garmin.stateDirectory}/garmin-public.sqlite"
    else
      site.garmin-empty;

  airDb =
    if cfg.air.enable then
      "${cfg.air.stateDirectory}/air-public.sqlite"
    else
      site.air-empty;

  # Each source is attached by the path the module is given and by nothing
  # else, and the attach set is the permission boundary: this process holds no
  # descriptor for a file it was not handed, whatever SQL arrives on /sql.
  attaches = lib.mapAttrsToList (
    name: path: "ATTACH ${sqlStr path} AS ${name} (TYPE sqlite, READ_ONLY)"
  ) (cfg.sources // { garmin = garminDb; air = airDb; });

  rollup = import ./nix/garmin-rollup.nix {
    exe = lib.getExe site.garmin-public;
    name = "timeline-garmin";
    stateName = "timeline";
    inherit (cfg.garmin) snapshotDir groups schedule;
    out = "${cfg.garmin.stateDirectory}/garmin-public.sqlite";
  };

  airRollup = import ./nix/garmin-rollup.nix {
    exe = lib.getExe site.air-public;
    name = "timeline-air";
    what = "air quality";
    stateName = "timeline-air";
    snapshotDir = cfg.air.purifierSnapshot;
    inherit (cfg.air) groups schedule;
    out = "${cfg.air.stateDirectory}/air-public.sqlite";
  };
in
{
  options.services.timeline = {
    enable = lib.mkEnableOption "the public timeline site (duckweb over the public-safe sources)";

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = ''
        Address to bind. Loopback by default: the edge that fronts the site reaches
        it over the tailnet, so a deployment sets this to the tailnet address.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8791;
      description = "Port to listen on.";
    };

    sources = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = {
        lastfm = "/var/lib/dbs/lastfm/music.db";
        reading = "/var/lib/dbs/api-read/readingList.db";
        parkrun = "/var/lib/dbs/parkrun/parkruns.db";
        chess = "/var/lib/dbs/chess/chess.db";
      };
      description = ''
        SQLite files attached read-only, by catalog name. These names are what
        the lane views read, so a deployment overrides paths and does not add
        or drop names. Nothing private belongs here: whatever is attached can
        be queried from /sql.
      '';
    };

    garmin = {
      enable = lib.mkEnableOption "publishing sanitised Garmin rollups (sleep nights and daily aggregates, no GPS and no raw samples)";

      snapshotDir = lib.mkOption {
        type = lib.types.path;
        default = "/garmin_datasette";
        description = "Directory with the full Garmin snapshots the sanitiser reads.";
      };

      groups = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "users" ];
        description = "Supplementary groups the sanitiser needs to read the snapshots.";
      };

      schedule = lib.mkOption {
        type = lib.types.str;
        default = "*:20";
        description = "OnCalendar expression for refreshing the public set; Garmin is scraped every few hours.";
      };

      stateDirectory = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = "/var/lib/timeline";
        description = "Where the sanitised file is written, world-readable.";
      };
    };

    air = {
      enable = lib.mkEnableOption "publishing the purifier's PM2.5 as daily averages (no samples, and nothing but PM2.5)";

      purifierSnapshot = lib.mkOption {
        type = lib.types.path;
        default = "/var/lib/timeline-private/purifier.sqlite";
        description = "The SQLite snapshot written by timeline-purifier-snapshot, which the sanitiser reads.";
      };

      groups = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Supplementary groups the sanitiser needs to read the snapshot.";
      };

      schedule = lib.mkOption {
        type = lib.types.str;
        default = "*:25";
        description = "OnCalendar expression for refreshing the daily rollup.";
      };

      stateDirectory = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = "/var/lib/timeline-air";
        description = "Where the rollup is written, world-readable.";
      };
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "1G";
      description = "systemd MemoryMax for the server; the public SQL box has no statement timeout, so this is the cap.";
    };

    cpuQuota = lib.mkOption {
      type = lib.types.str;
      default = "200%";
      description = "systemd CPUQuota for the server.";
    };

    memoryLimit = lib.mkOption {
      type = lib.types.str;
      default = "768MB";
      description = "DuckDB's own memory_limit, below memoryMax so a query errors before the unit is killed.";
    };

    threads = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "DuckDB worker threads.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.duckweb.enable = true;
    services.duckweb.servers.timeline = {
      inherit (cfg) address port memoryMax;
      extensions = [
        duckwebPkgs.duckweb.extensionFile
        duckwebPkgs.svg-charts.extensionFile
        "${site.sqlite-scanner}/sqlite_scanner.duckdb_extension"
      ];
      setup = [
        "SET memory_limit = ${sqlStr cfg.memoryLimit}"
        "SET threads = ${toString cfg.threads}"
        "SET temp_directory = '/var/lib/timeline-web/tmp'"
        "SET max_temp_directory_size = '1GB'"
      ]
      ++ attaches
      ++ [
        ".read ${site.app}/views-shared.sql"
        ".read ${site.app}/views-garmin.sql"
        ".read ${site.app}/lanes-public.sql"
        ".read ${site.app}/examples-public.sql"
        ".read ${site.app}/examples-air-public.sql"
        ".read ${site.app}/instance-public.sql"
        ".read ${site.app}/client-config.sql"
        ".read ${site.app}/core.sql"
        ".read ${site.app}/routes-public.sql"
        "CREATE OR REPLACE MACRO is_server() AS (true)"
        # Last, so everything above could still read files. duckweb_serve runs
        # after setup and sets preserve_insertion_order itself, which a locked
        # configuration refuses, so the lock is not taken; the SQL box only ever
        # runs a single SELECT, which cannot SET anything.
        "SET enable_external_access = false"
      ];
      sites.timeline = {
        assets = site.assets;
        searchPath =
          "memory.main,"
          + lib.concatStringsSep "," (map (n: "${n}.main") (lib.attrNames cfg.sources ++ [ "garmin" "air" ]));
      };
    };

    systemd.services.duckweb-timeline = {
      wants = lib.optional cfg.garmin.enable "timeline-garmin-public.service" ++ lib.optional cfg.air.enable "timeline-air-public.service";
      after = lib.optional cfg.garmin.enable "timeline-garmin-public.service" ++ lib.optional cfg.air.enable "timeline-air-public.service";
      serviceConfig = (import ./nix/hardening.nix) // {
        CPUQuota = cfg.cpuQuota;
      };
    };

    systemd.services.timeline-garmin-public = lib.mkIf cfg.garmin.enable rollup.service;
    users.users.timeline-garmin = lib.mkIf cfg.garmin.enable rollup.user;
    users.groups.timeline-garmin = lib.mkIf cfg.garmin.enable { };
    systemd.timers.timeline-garmin-public = lib.mkIf cfg.garmin.enable rollup.timer;

    systemd.services.timeline-air-public = lib.mkIf cfg.air.enable airRollup.service;
    users.users.timeline-air = lib.mkIf cfg.air.enable airRollup.user;
    users.groups.timeline-air = lib.mkIf cfg.air.enable { };
    systemd.timers.timeline-air-public = lib.mkIf cfg.air.enable airRollup.timer;
  };
}
