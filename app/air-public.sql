-- Reads the purifier snapshot and fills the only air data the public instance
-- may hold: PM2.5 as one row per UTC day. Power, mode and fan level stay out.
-- Variables:
--   purifier   the SQLite snapshot written by timeline-purifier-snapshot
--   out        path of the SQLite file to write
ATTACH getvariable('purifier') AS p (TYPE sqlite, READ_ONLY);
ATTACH getvariable('out') AS pub (TYPE sqlite);

.read air-schema.sql

INSERT INTO pub.pm25_daily
SELECT strftime(CAST(recorded_at AS TIMESTAMP), '%Y-%m-%d'),
       round(avg(pm25_ugm3), 1), max(pm25_ugm3), count(*)
FROM p.status
WHERE pm25_ugm3 IS NOT NULL
GROUP BY 1
ORDER BY 1;
