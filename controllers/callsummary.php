<?php
/**
 * Direct PBX CDR call summary (call-report-api/call-summary.php contract).
 *
 * GET /callsummary
 *   extensions (required), from, to, direction, status, search|number
 *
 * Auth: Bearer JWT with read permission. Date range is bounded by
 * automasapi_cdr_report_max_days; omitted dates default to the most recent window.
 */
class callsummary extends rest {

    function __construct($f3) {
        parent::__construct($f3, 0, 0);
        cdrreport::prepareResponse();
    }

    public function get($f3, $from_child = 0) {
        $filters = cdrreport::reportFilters($f3);
        $pdo = cdrreport::pdo($f3);

        try {
            cdrreport::buildLogicalReport($pdo, $filters['extensions'], $filters['from'], $filters['to'], $filters['search']);
            list($whereSql, $params) = cdrreport::logicalWhere($filters, 'summary');

            $stmt = $pdo->prepare("SELECT
                COUNT(*) total_calls,
                SUM(final_status = 'ANSWERED') answered_calls,
                SUM(final_status = 'NO ANSWER') no_answer_calls,
                SUM(final_status = 'BUSY') busy_calls,
                SUM(final_status = 'FAILED') failed_calls,
                SUM(final_status = 'CONGESTION') congestion_calls,
                SUM(normalized_direction = 'inbound') inbound_calls,
                SUM(normalized_direction = 'inbound' AND final_status = 'ANSWERED') inbound_answered,
                SUM(normalized_direction = 'inbound' AND final_status = 'NO ANSWER') inbound_missed,
                SUM(normalized_direction = 'inbound' AND final_status = 'FAILED') inbound_failed,
                SUM(normalized_direction = 'outbound') outbound_calls,
                SUM(normalized_direction = 'outbound' AND final_status = 'ANSWERED') outbound_answered,
                SUM(normalized_direction = 'outbound' AND final_status <> 'ANSWERED') outbound_unanswered,
                SUM(normalized_direction = 'outbound' AND final_status = 'FAILED') outbound_failed,
                COALESCE(SUM(IF(normalized_direction = 'inbound', max_duration, 0)), 0) inbound_duration,
                COALESCE(SUM(IF(normalized_direction = 'inbound', max_billsec, 0)), 0) inbound_talk_time,
                COALESCE(SUM(IF(normalized_direction = 'inbound', ring_time, 0)), 0) inbound_ring_time,
                COALESCE(SUM(IF(normalized_direction = 'outbound', max_duration, 0)), 0) outbound_duration,
                COALESCE(SUM(IF(normalized_direction = 'outbound', max_billsec, 0)), 0) outbound_talk_time,
                COALESCE(SUM(IF(normalized_direction = 'outbound', ring_time, 0)), 0) outbound_ring_time,
                COALESCE(SUM(max_duration), 0) total_duration,
                COALESCE(SUM(max_billsec), 0) total_talk_time,
                COALESCE(SUM(ring_time), 0) total_ring_time,
                COALESCE(SUM(has_recording), 0) recording_count,
                SUM(final_status = 'ANSWERED' AND max_billsec < 30) under_30s,
                SUM(final_status = 'ANSWERED' AND max_billsec >= 30 AND max_billsec < 60) from_30s_to_1m,
                SUM(final_status = 'ANSWERED' AND max_billsec >= 60 AND max_billsec < 300) from_1m_to_5m,
                SUM(final_status = 'ANSWERED' AND max_billsec >= 300 AND max_billsec < 900) from_5m_to_15m,
                SUM(final_status = 'ANSWERED' AND max_billsec >= 900) over_15m
                FROM tmp_call_report_logical{$whereSql}");
            $stmt->execute($params);
            $fetched = $stmt->fetch(PDO::FETCH_ASSOC);
            $totals = $fetched ? $fetched : array();

            $dailyStmt = $pdo->prepare("SELECT DATE(min_calldate) date, COUNT(*) total,
                SUM(final_status = 'ANSWERED') answered, SUM(final_status <> 'ANSWERED') missed,
                SUM(normalized_direction = 'inbound') inbound, SUM(normalized_direction = 'outbound') outbound
                FROM tmp_call_report_logical{$whereSql} GROUP BY DATE(min_calldate) ORDER BY date");
            $dailyStmt->execute($params);
            $dailyRows = $dailyStmt->fetchAll(PDO::FETCH_ASSOC);

            $hourlyStmt = $pdo->prepare("SELECT HOUR(min_calldate) hour, COUNT(*) total,
                SUM(final_status = 'ANSWERED') answered FROM tmp_call_report_logical{$whereSql}
                GROUP BY HOUR(min_calldate) ORDER BY hour");
            $hourlyStmt->execute($params);
            $hourlyRows = $hourlyStmt->fetchAll(PDO::FETCH_ASSOC);

            $extensionStmt = $pdo->prepare("SELECT normalized_extension extension, COUNT(*) total,
                SUM(final_status = 'ANSWERED') answered, SUM(final_status <> 'ANSWERED') missed,
                SUM(normalized_direction = 'inbound') inbound, SUM(normalized_direction = 'outbound') outbound,
                COALESCE(SUM(max_billsec), 0) talk_time FROM tmp_call_report_logical{$whereSql}
                GROUP BY normalized_extension ORDER BY total DESC");
            $extensionStmt->execute($params);
            $extensionRows = $extensionStmt->fetchAll(PDO::FETCH_ASSOC);

            cdrreport::dropTempTables($pdo);
        } catch (Exception $e) {
            cdrreport::databaseError($e);
        }

        $get = function ($key) use ($totals) {
            return isset($totals[$key]) ? (int)$totals[$key] : 0;
        };
        $average = function ($value, $count) {
            return $count ? (int)round($value / $count) : 0;
        };
        $rate = function ($value, $count) {
            return $count ? round($value * 100 / $count, 1) : 0.0;
        };

        $totalCalls = $get('total_calls');
        $answered = $get('answered_calls');
        $inboundCalls = $get('inbound_calls');
        $inboundAnswered = $get('inbound_answered');
        $outboundCalls = $get('outbound_calls');
        $outboundAnswered = $get('outbound_answered');

        $brackets = array();
        foreach (array('under_30s', 'from_30s_to_1m', 'from_1m_to_5m', 'from_5m_to_15m', 'over_15m') as $bracket) {
            $brackets[$bracket] = $get($bracket);
        }

        $daily = array();
        foreach ($dailyRows as $row) {
            $daily[] = array(
                'date' => $row['date'],
                'total' => (int)$row['total'],
                'answered' => (int)$row['answered'],
                'missed' => (int)$row['missed'],
                'inbound' => (int)$row['inbound'],
                'outbound' => (int)$row['outbound'],
            );
        }

        $hourly = array();
        foreach ($hourlyRows as $row) {
            $hourly[] = array(
                'hour' => (int)$row['hour'],
                'total' => (int)$row['total'],
                'answered' => (int)$row['answered'],
            );
        }

        $extensionBreakdown = array();
        foreach ($extensionRows as $row) {
            $extensionBreakdown[] = array(
                'extension' => (string)$row['extension'],
                'total' => (int)$row['total'],
                'answered' => (int)$row['answered'],
                'missed' => (int)$row['missed'],
                'inbound' => (int)$row['inbound'],
                'outbound' => (int)$row['outbound'],
                'talk_time' => (int)$row['talk_time'],
            );
        }

        $summary = array(
            'total_calls' => $totalCalls,
            'answered_calls' => $answered,
            'no_answer_calls' => $get('no_answer_calls'),
            'busy_calls' => $get('busy_calls'),
            'failed_calls' => $get('failed_calls'),
            'congestion_calls' => $get('congestion_calls'),
            'answer_rate' => $rate($answered, $totalCalls),
            'miss_rate' => $rate($totalCalls - $answered, $totalCalls),
            'inbound_calls' => $inboundCalls,
            'inbound_answered' => $inboundAnswered,
            'inbound_missed' => $get('inbound_missed'),
            'inbound_failed' => $get('inbound_failed'),
            'inbound_answer_rate' => $rate($inboundAnswered, $inboundCalls),
            'inbound_duration' => $get('inbound_duration'),
            'inbound_talk_time' => $get('inbound_talk_time'),
            'inbound_ring_time' => $get('inbound_ring_time'),
            'inbound_avg_duration' => $average($get('inbound_duration'), $inboundCalls),
            'inbound_avg_talk_time' => $average($get('inbound_talk_time'), $inboundAnswered),
            'inbound_avg_ring_time' => $average($get('inbound_ring_time'), $inboundCalls),
            'outbound_calls' => $outboundCalls,
            'outbound_answered' => $outboundAnswered,
            'outbound_unanswered' => $get('outbound_unanswered'),
            'outbound_failed' => $get('outbound_failed'),
            'outbound_answer_rate' => $rate($outboundAnswered, $outboundCalls),
            'outbound_duration' => $get('outbound_duration'),
            'outbound_talk_time' => $get('outbound_talk_time'),
            'outbound_ring_time' => $get('outbound_ring_time'),
            'outbound_avg_duration' => $average($get('outbound_duration'), $outboundCalls),
            'outbound_avg_talk_time' => $average($get('outbound_talk_time'), $outboundAnswered),
            'outbound_avg_ring_time' => $average($get('outbound_ring_time'), $outboundCalls),
            'total_duration' => $get('total_duration'),
            'total_talk_time' => $get('total_talk_time'),
            'total_ring_time' => $get('total_ring_time'),
            'average_duration' => $average($get('total_duration'), $totalCalls),
            'average_talk_time' => $average($get('total_talk_time'), $answered),
            'duration_brackets' => $brackets,
            'recording_count' => $get('recording_count'),
        );

        cdrreport::respond(array(
            'success' => true,
            'filters' => cdrreport::publicFilters($filters),
            'summary' => $summary,
            'status_breakdown' => array(
                'ANSWERED' => $answered,
                'NO ANSWER' => $get('no_answer_calls'),
                'BUSY' => $get('busy_calls'),
                'FAILED' => $get('failed_calls'),
                'CONGESTION' => $get('congestion_calls'),
            ),
            'direction_breakdown' => array(
                'inbound' => $inboundCalls,
                'outbound' => $outboundCalls,
            ),
            'daily' => $daily,
            'hourly' => $hourly,
            'extensions' => $extensionBreakdown,
        ));
    }
}
