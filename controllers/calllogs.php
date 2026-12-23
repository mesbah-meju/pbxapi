<?php
/**
 * Direct PBX CDR call logs (call-report-api/call-logs.php contract).
 *
 * GET /calllogs
 *   extensions (required), from, to, direction, status, search|number, page, per_page
 *
 * Auth: Bearer JWT with read permission. Date range is bounded by
 * automasapi_cdr_report_max_days; omitted dates default to the most recent window.
 */
class calllogs extends rest {

    const MAX_PER_PAGE = 100;

    function __construct($f3) {
        parent::__construct($f3, 0, 0);
        cdrreport::prepareResponse();
    }

    public function get($f3, $from_child = 0) {
        $filters = cdrreport::reportFilters($f3);
        $page = max(1, min(100000, (int)cdrreport::req($f3, 'page', 1)));
        $perPage = max(1, min(self::MAX_PER_PAGE, (int)cdrreport::req($f3, 'per_page', 50)));
        $pdo = cdrreport::pdo($f3);

        try {
            cdrreport::buildLogicalReport($pdo, $filters['extensions'], $filters['from'], $filters['to'], $filters['search']);
            list($whereSql, $params) = cdrreport::logicalWhere($filters, 'log');

            $countStmt = $pdo->prepare("SELECT COUNT(*) FROM tmp_call_report_logical{$whereSql}");
            $countStmt->execute($params);
            $total = (int)$countStmt->fetchColumn();
            $lastPage = $total ? (int)ceil($total / $perPage) : 1;
            $offset = ($page - 1) * $perPage;

            $pageStmt = $pdo->prepare("SELECT normalized_linkedid, normalized_extension,
                normalized_direction, min_calldate, max_calldate, final_status, max_duration,
                max_billsec, has_recording FROM tmp_call_report_logical{$whereSql}
                ORDER BY max_calldate DESC, normalized_linkedid DESC
                LIMIT {$perPage} OFFSET {$offset}");
            $pageStmt->execute($params);
            $pageRows = $pageStmt->fetchAll(PDO::FETCH_ASSOC);

            $details = array();
            if ($pageRows) {
                $placeholders = array();
                $detailParams = array();
                foreach ($pageRows as $index => $row) {
                    $placeholder = ':detail_' . $index;
                    $placeholders[] = $placeholder;
                    $detailParams[$placeholder] = $row['normalized_linkedid'];
                }
                $detailStmt = $pdo->prepare("SELECT n.* FROM tmp_call_report_normalized n
                    WHERE n.normalized_linkedid IN (" . implode(',', $placeholders) . ")
                    ORDER BY n.calldate DESC, n.billsec DESC, n.duration DESC");
                $detailStmt->execute($detailParams);
                $details = $detailStmt->fetchAll(PDO::FETCH_ASSOC);
            }

            cdrreport::dropTempTables($pdo);
        } catch (Exception $e) {
            cdrreport::databaseError($e);
        }

        $data = array();
        if ($pageRows) {
            $selected = array();
            foreach ($pageRows as $row) {
                $key = $row['normalized_linkedid'] . '|' . $row['normalized_extension'] . '|' . $row['normalized_direction'];
                $selected[$key] = $row;
            }

            $calls = array();
            foreach ($details as $row) {
                $key = $row['normalized_linkedid'] . '|' . $row['normalized_extension'] . '|' . $row['normalized_direction'];
                if (!isset($selected[$key]) || isset($calls[$key])) {
                    continue;
                }
                $logical = $selected[$key];
                $recording = !empty($row['recordingfile']) ? basename($row['recordingfile']) : null;
                $calls[$key] = array(
                    'calldate' => $logical['max_calldate'],
                    'extension' => (string)$logical['normalized_extension'],
                    'direction' => $logical['normalized_direction'],
                    'number' => $row['normalized_number'] !== '' ? $row['normalized_number'] : null,
                    'did' => !empty($row['did']) ? $row['did'] : null,
                    'status' => $logical['final_status'],
                    'duration' => (int)$logical['max_duration'],
                    'talk_time' => (int)$logical['max_billsec'],
                    'recordingfile' => $recording,
                    'has_recording' => ((int)$logical['has_recording']) === 1,
                    'recording_size' => null,
                    'channel' => !empty($row['channel']) ? $row['channel'] : null,
                    'dstchannel' => !empty($row['dstchannel']) ? $row['dstchannel'] : null,
                    'uniqueid' => $row['uniqueid'],
                    'linkedid' => $row['normalized_linkedid'],
                );
            }
            foreach ($pageRows as $row) {
                $key = $row['normalized_linkedid'] . '|' . $row['normalized_extension'] . '|' . $row['normalized_direction'];
                if (isset($calls[$key])) {
                    $data[] = $calls[$key];
                }
            }
        }

        cdrreport::respond(array(
            'success' => true,
            'filters' => cdrreport::publicFilters($filters),
            'data' => $data,
            'pagination' => array(
                'page' => $page,
                'per_page' => $perPage,
                'total' => $total,
                'last_page' => $lastPage,
            ),
        ));
    }
}
