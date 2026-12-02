# Static JSON endpoints: each runs one SQL query over the public sources on a
# cron schedule and writes the rows to <outDirectory>/<name>.json, for a web
# server to serve as plain files. Another site reads a small, fresh, cacheable
# file instead of querying anything itself. Closed over the flake's own outputs
# like export-module.nix.
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.timeline-endpoints;
  site = self.packages.${pkgs.stdenv.hostPlatform.system};
  cronToCalendar = import ./nix/cron.nix { inherit lib; };

  # Same rule as the export: whatever is attached can be selected from, so
  # nothing private is ever handed to a query.
  forbidden = name: lib.hasPrefix "garmin_" name || lib.elem name [ "chat" "archive" "purifier" ];
  rawGarmin = path: lib.hasInfix "james_garmin" (toString path);

  sourceArgs = lib.escapeShellArgs (lib.mapAttrsToList (name: path: "${name}=${toString path}") cfg.sources);

  unit = name: ep: {
    description = "timeline: refresh the ${name} endpoint";
    serviceConfig = {
      Type = "oneshot";
      User = "timeline-endpoints";
      Group = "timeline-endpoints";
      SupplementaryGroups = cfg.groups;
      StateDirectory = "timeline-endpoints";
      StateDirectoryMode = "0755";
      UMask = "0022";
      PrivateNetwork = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ cfg.outDirectory ];
      MemoryMax = cfg.memoryMax;
      CPUQuota = cfg.cpuQuota;
    };
    script = "${lib.getExe site.timeline-endpoint} ${lib.escapeShellArg "${cfg.outDirectory}/${name}.json"} ${pkgs.writeText "timeline-endpoint-${name}.sql" ep.sql} ${sourceArgs}";
  };

  timer = ep: {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = cronToCalendar ep.cron;
      # A deploy should not leave the file missing until the next tick.
      OnActiveSec = "30s";
      Persistent = true;
    };
  };
in
{
  options.services.timeline-endpoints = {
    enable = lib.mkEnableOption "writing SQL query results as static JSON files on a schedule";

    endpoints = lib.mkOption {
      default = { };
      example = lib.literalExpression ''
        {
          music = {
            cron = "*/5 * * * *";
            sql = "SELECT t.name AS song FROM lastfm.listens l JOIN lastfm.tracks t ON t.id = l.tracks_id ORDER BY l.date_uts DESC LIMIT 1";
          };
        }
      '';
      description = ''
        Endpoints by name. `<name>` becomes `<outDirectory>/<name>.json`: a JSON
        array with one object per row, `[]` for no rows. A run that fails keeps
        the previous file.
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            sql = lib.mkOption {
              type = lib.types.lines;
              description = ''
                One SELECT over the attached sources, referred to as
                `<source>.<table>`, e.g. `lastfm.listens`. A trailing semicolon
                is dropped.
              '';
            };
            cron = lib.mkOption {
              type = lib.types.str;
              example = "*/5 * * * *";
              description = ''
                Five-field cron (minute hour day-of-month month day-of-week), or
                @hourly, @daily, @weekly, @monthly, @yearly. Fields take `*`,
                numbers, ranges, `*/n` or `a-b/n` steps and comma lists. Setting
                both day-of-month and day-of-week is an error: cron ORs them and
                systemd ANDs them.
              '';
            };
          };
        }
      );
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
        SQLite files attached read-only, by catalog name. Every one must exist
        or every endpoint fails, so name only what is there. Add `garmin` and
        `air` with the sanitised rollups from services.timeline to query them;
        never the raw Garmin snapshots, chat, archive or purifier.
      '';
    };

    outDirectory = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/timeline-endpoints";
      description = "Where the files land, world-readable, for a web server to serve.";
    };

    groups = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Supplementary groups the runner needs to read the sources.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "512M";
      description = "systemd MemoryMax for each run.";
    };

    cpuQuota = lib.mkOption {
      type = lib.types.str;
      default = "100%";
      description = "systemd CPUQuota for each run.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (n: builtins.match "[a-z0-9][a-z0-9_-]*" n != null) (lib.attrNames cfg.endpoints);
        message = "services.timeline-endpoints.endpoints: names are lowercase letters, digits, - and _, starting with a letter or digit, since each becomes <name>.json.";
      }
      {
        assertion = lib.all (n: builtins.match "[A-Za-z_][A-Za-z0-9_]*" n != null) (lib.attrNames cfg.sources);
        message = "services.timeline-endpoints.sources: names must be plain SQL identifiers.";
      }
      {
        assertion = lib.all (n: !forbidden n) (lib.attrNames cfg.sources);
        message = "services.timeline-endpoints.sources: raw Garmin, chat, archive and purifier are private and never published.";
      }
      {
        assertion = lib.all (p: !rawGarmin p) (lib.attrValues cfg.sources);
        message = "services.timeline-endpoints.sources: a raw Garmin snapshot is never published; point `garmin` at the sanitised rollups.";
      }
      {
        assertion = lib.all (p: !(lib.hasInfix "purifier" (toString p))) (lib.attrValues cfg.sources);
        message = "services.timeline-endpoints.sources: the purifier snapshot is never published; point `air` at the daily rollup.";
      }
    ];

    users.users.timeline-endpoints = {
      isSystemUser = true;
      group = "timeline-endpoints";
    };
    users.groups.timeline-endpoints = { };

    systemd.services = lib.mapAttrs' (name: ep: lib.nameValuePair "timeline-endpoint-${name}" (unit name ep)) cfg.endpoints;
    systemd.timers = lib.mapAttrs' (name: ep: lib.nameValuePair "timeline-endpoint-${name}" (timer ep)) cfg.endpoints;
  };
}
