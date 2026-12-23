<?php
/**
 * Direct PBX CDR call recording (call-report-api/recording.php contract).
 *
 * GET /callrecording?linkedid=...&extension=100[&download=1]
 *
 * Auth: Bearer JWT with read and recordings permissions (admin implies both).
 * The extension must be a party to the call, the file must resolve inside the
 * configured recording directory, and every served recording is audit-logged.
 * Supports HTTP Range for audio seeking.
 */
class callrecording extends rest {

    function __construct($f3) {
        parent::__construct($f3, 0, 0);
        security::requirePermission($f3, security::PERM_RECORDINGS);
        cdrreport::prepareResponse();
    }

    public function get($f3, $from_child = 0) {
        $linkedId = trim((string)cdrreport::req($f3, 'linkedid', ''));
        $extension = trim((string)cdrreport::req($f3, 'extension', ''));

        if ($linkedId === '' || $extension === '' || !preg_match('/^[0-9]{1,20}$/', $extension)) {
            cdrreport::fail(422, 'invalid_request', 'linkedid and extension are required.');
        }
        $epoch = cdrreport::linkedidEpoch($linkedId);
        if ($epoch === null) {
            cdrreport::fail(422, 'invalid_linkedid', 'linkedid is not a valid Asterisk call identifier.');
        }

        // Bound the lookup to the calldate index around the id's embedded start time.
        // The window absorbs PHP/MariaDB timezone differences and long or transferred calls.
        $window = array(
            ':window_from' => date('Y-m-d H:i:s', $epoch - 86400),
            ':window_to' => date('Y-m-d H:i:s', $epoch + 2 * 86400),
        );

        $pdo = cdrreport::pdo($f3);

        try {
            $hasLinkedId = cdrreport::hasColumn($pdo, 'cdr', 'linkedid');
            $hasRecording = cdrreport::hasColumn($pdo, 'cdr', 'recordingfile');
            if (!$hasRecording) {
                cdrreport::fail(404, 'recording_not_found', 'Recording not found.');
            }

            if ($hasLinkedId) {
                $idWhere = '(linkedid = :linkedid OR uniqueid = :linkedid_unique)';
            } else {
                $idWhere = 'uniqueid = :linkedid_unique';
            }
            $idParams = array(':linkedid_unique' => $linkedId);
            if ($hasLinkedId) {
                $idParams[':linkedid'] = $linkedId;
            }
            $idWhere .= ' AND calldate >= :window_from AND calldate < :window_to';
            $idParams = array_merge($idParams, $window);

            $verifyStmt = $pdo->prepare("
                SELECT calldate
                FROM cdr
                WHERE {$idWhere}
                  AND (
                        src = :src_extension OR dst = :dst_extension
                        OR channel LIKE :sip_channel OR channel LIKE :pjsip_channel
                        OR dstchannel LIKE :sip_dstchannel OR dstchannel LIKE :pjsip_dstchannel
                  )
                LIMIT 1
            ");
            $verifyStmt->execute(array_merge($idParams, array(
                ':src_extension' => $extension,
                ':dst_extension' => $extension,
                ':sip_channel' => 'SIP/' . $extension . '-%',
                ':pjsip_channel' => 'PJSIP/' . $extension . '-%',
                ':sip_dstchannel' => 'SIP/' . $extension . '-%',
                ':pjsip_dstchannel' => 'PJSIP/' . $extension . '-%',
            )));
            if (!$verifyStmt->fetch()) {
                cdrreport::fail(404, 'call_not_found', 'Call not found for this extension.');
            }

            $recStmt = $pdo->prepare("
                SELECT calldate, recordingfile, billsec, duration
                FROM cdr
                WHERE {$idWhere}
                  AND recordingfile IS NOT NULL AND recordingfile <> ''
                ORDER BY CASE WHEN billsec > 0 THEN 1 ELSE 0 END DESC,
                         billsec DESC, duration DESC, calldate DESC
                LIMIT 20
            ");
            $recStmt->execute($idParams);
            $recordingRows = $recStmt->fetchAll(PDO::FETCH_ASSOC);
        } catch (Exception $e) {
            cdrreport::databaseError($e);
        }
        $pdo = null;

        if (!$recordingRows) {
            cdrreport::fail(404, 'recording_not_found', 'Recording not found.');
        }

        $baseDir = (string)$f3->get('CDR_RECORDING_DIR');
        if ($baseDir === '' || !is_dir($baseDir)) {
            cdrreport::fail(503, 'recording_dir_unavailable', 'Recording directory is not available.');
        }

        $resolved = null;
        foreach ($recordingRows as $row) {
            $resolved = cdrreport::resolveRecording($baseDir, $row['recordingfile'], $row['calldate']);
            if ($resolved !== null) {
                break;
            }
        }
        if ($resolved === null) {
            cdrreport::fail(404, 'recording_file_not_found', 'Recording file not found on disk.');
        }

        $filePath = $resolved['path'];
        $recordingFile = $resolved['name'];
        $fileSize = filesize($filePath);
        if ($fileSize === false || $fileSize <= 44) {
            cdrreport::fail(404, 'recording_empty', 'Recording is empty or unavailable.');
        }

        $download = (string)cdrreport::req($f3, 'download', '') === '1';
        $streamPath = $filePath;
        $converted = false;

        // Browsers cannot play Asterisk GSM/μ-law WAVs — convert to PCM WAV for playback.
        if (!$download) {
            $convertedPath = cdrreport::browserWav($filePath);
            if ($convertedPath !== null) {
                $streamPath = $convertedPath;
                $converted = true;
                $recordingFile = preg_replace('/\.[^.]+$/', '', $recordingFile) . '.wav';
                $fileSize = filesize($streamPath);
            }
        }

        $httpRange = isset($_SERVER['HTTP_RANGE']) ? (string)$_SERVER['HTTP_RANGE'] : '';
        $isRangeContinuation = preg_match('/^bytes=([1-9][0-9]*)-/', $httpRange) === 1;
        if (!$isRangeContinuation) {
            security::logEvent('recording_access', array(
                'user' => (string)$f3->get('AUTH_USER'),
                'linkedid' => $linkedId,
                'extension' => $extension,
                'file' => $recordingFile,
                'download' => $download ? '1' : '0',
            ));
        }

        $ext = strtolower(pathinfo($streamPath, PATHINFO_EXTENSION));
        $types = array(
            'wav' => 'audio/wav',
            'mp3' => 'audio/mpeg',
            'gsm' => 'audio/gsm',
            'ogg' => 'audio/ogg',
        );
        $contentType = $converted
            ? 'audio/wav'
            : (isset($types[$ext]) ? $types[$ext] : 'application/octet-stream');

        $handle = fopen($streamPath, 'rb');
        if ($handle === false) {
            cdrreport::fail(500, 'recording_unreadable', 'Unable to open recording file.');
        }

        $start = 0;
        $end = $fileSize - 1;
        $length = $fileSize;
        if ($httpRange !== '' && preg_match('/^bytes=(\d*)-(\d*)$/', trim($httpRange), $rangeMatches)
            && ($rangeMatches[1] !== '' || $rangeMatches[2] !== '')) {
            if ($rangeMatches[1] === '') {
                // Suffix range: last N bytes.
                $start = max(0, $fileSize - (int)$rangeMatches[2]);
            } else {
                $start = (int)$rangeMatches[1];
                if ($rangeMatches[2] !== '') {
                    $end = min((int)$rangeMatches[2], $fileSize - 1);
                }
            }
            if ($start > $end) {
                fclose($handle);
                http_response_code(416);
                header('Content-Range: bytes */' . $fileSize);
                die();
            }
            $length = $end - $start + 1;
            http_response_code(206);
            header('Content-Range: bytes ' . $start . '-' . $end . '/' . $fileSize);
        }

        header('Content-Type: ' . $contentType);
        header('Content-Length: ' . $length);
        header(($download ? 'Content-Disposition: attachment; filename="' : 'Content-Disposition: inline; filename="')
            . $recordingFile . '"');
        header('Accept-Ranges: bytes');
        header('Cache-Control: private, no-store');
        header('X-Content-Type-Options: nosniff');
        header('X-Recording-Converted: ' . ($converted ? '1' : '0'));

        if ($start > 0) {
            fseek($handle, $start);
        }
        $remaining = $length;
        while (!feof($handle) && $remaining > 0) {
            $buffer = fread($handle, min(8192, $remaining));
            if ($buffer === false || $buffer === '') {
                break;
            }
            echo $buffer;
            $remaining -= strlen($buffer);
            flush();
            if (connection_aborted()) {
                break;
            }
        }
        fclose($handle);
        die();
    }
}
