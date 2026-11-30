-- The shape of the air quality data the public instance may hold: one row per
-- day, never a sample. Written into a SQLite file attached as pub, for the same
-- reason as the Garmin rollups.
CREATE TABLE pub.pm25_daily("day" VARCHAR, pm25_avg DOUBLE, pm25_max DOUBLE, samples BIGINT);
