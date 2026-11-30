-- Air quality examples for the public instance, over the daily PM2.5 rollup
-- alone. Loaded after examples-public.sql. The guideline lines are the WHO 2021
-- levels: 15 µg/m³ for a 24-hour mean, 5 µg/m³ for the annual mean.

INSERT INTO examples SELECT * FROM (VALUES
  (6, 'Air quality', 1, 'Air quality by day',
   'The average PM2.5 for each of the last 60 days recorded, against the WHO guideline levels.',
   $$SELECT svg_chart(
  list({'day': "day", 'PM2.5 (µg/m³)': pm25_avg, 'WHO 24-hour (15)': 15, 'WHO annual (5)': 5} ORDER BY "day"),
  {'type': 'line', 'title': 'Average PM2.5 per day', 'aspect_ratio': 3, 'series': [
     {'key': 'PM2.5 (µg/m³)'}, {'key': 'WHO 24-hour (15)'}, {'key': 'WHO annual (5)'}]}
) AS chart
FROM (SELECT * FROM air.pm25_daily ORDER BY "day" DESC LIMIT 60)$$),
  (6, 'Air quality', 2, 'Air quality by month',
   'The average of the daily PM2.5 in each month, against the WHO annual guideline.',
   $$SELECT svg_chart(
  list({'month': m, 'PM2.5 (µg/m³)': pm25, 'WHO annual (5)': 5} ORDER BY m),
  {'type': 'line', 'title': 'Average PM2.5 per month', 'aspect_ratio': 3, 'series': [
     {'key': 'PM2.5 (µg/m³)'}, {'key': 'WHO annual (5)'}]}
) AS chart
FROM (
  SELECT left("day", 7) AS m, round(avg(pm25_avg), 1) AS pm25
  FROM air.pm25_daily
  GROUP BY 1
)$$),
  (6, 'Air quality', 3, 'Days over the WHO limit',
   'How many recorded days averaged above the 24-hour guideline of 15 µg/m³, by month.',
   $$SELECT left("day", 7) AS month, count(*) AS days_recorded,
       count(*) FILTER (pm25_avg > 15) AS days_over_15, max(pm25_max) AS worst_reading
FROM air.pm25_daily
GROUP BY 1
ORDER BY 1$$)
) t(gn, grp, ord, title, descr, sql);
