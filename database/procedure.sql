SET GLOBAL event_scheduler = ON;

DELIMITER $$

CREATE PROCEDURE sp_rollup_daily_readings()
BEGIN
    START TRANSACTION;

    INSERT INTO daily_summaries (device_id, `date`, total_ml, valve_opens, valve_open_s, avg_weight_g)
    SELECT device_id, day, total_ml, valve_opens, valve_open_s, avg_weight_g
    FROM (
        SELECT
            v.device_id,
            v.day,
            COALESCE(i.total_ml, 0) AS total_ml,
            v.valve_opens,
            v.valve_open_s,
            i.avg_weight_g
        FROM (
            SELECT
                device_id,
                DATE(recorded_at) AS day,
                SUM(CASE WHEN valve_open = 1 AND (prev_valve_open = 0 OR prev_valve_open IS NULL)
                         THEN 1 ELSE 0 END) AS valve_opens,
                SUM(CASE WHEN valve_open = 1 AND next_recorded_at IS NOT NULL
                         THEN TIMESTAMPDIFF(SECOND, recorded_at, next_recorded_at) ELSE 0 END) AS valve_open_s
            FROM (
                SELECT
                    device_id, recorded_at, valve_open,
                    LAG(valve_open) OVER (PARTITION BY device_id, DATE(recorded_at) ORDER BY recorded_at)  AS prev_valve_open,
                    LEAD(recorded_at) OVER (PARTITION BY device_id, DATE(recorded_at) ORDER BY recorded_at) AS next_recorded_at
                FROM readings
                WHERE recorded_at < CURDATE()
            ) seq
            GROUP BY device_id, DATE(recorded_at)
        ) v
        LEFT JOIN (
            SELECT
                device_id,
                DATE(recorded_at) AS day,
                SUM(CASE WHEN prev_weight_g - weight_g > 3.0 THEN prev_weight_g - weight_g ELSE 0 END) AS total_ml,
                AVG(weight_g) AS avg_weight_g
            FROM (
                SELECT
                    device_id, recorded_at, weight_g,
                    LAG(weight_g) OVER (PARTITION BY device_id, DATE(recorded_at) ORDER BY recorded_at) AS prev_weight_g
                FROM readings
                WHERE calibrated = 1 AND recorded_at < CURDATE()
            ) cseq
            GROUP BY device_id, DATE(recorded_at)
        ) i ON i.device_id = v.device_id AND i.day = v.day
    ) agg
    ON DUPLICATE KEY UPDATE
        total_ml     = VALUES(total_ml),
        valve_opens  = VALUES(valve_opens),
        valve_open_s = VALUES(valve_open_s),
        avg_weight_g = VALUES(avg_weight_g);

    DELETE FROM readings WHERE recorded_at < CURDATE();

    COMMIT;
END$$

DELIMITER ;

CREATE EVENT IF NOT EXISTS ev_rollup_daily_readings
ON SCHEDULE EVERY 1 DAY
STARTS (DATE(NOW()) + INTERVAL 1 DAY)
ON COMPLETION PRESERVE
DO CALL sp_rollup_daily_readings();