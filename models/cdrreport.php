<?php

/**
 * Direct PBX CDR reporting helpers for /callsummary, /calllogs, /callrecording
 * and /calllivestatus.
 *
 * Runs on the installer-managed read-only report account (CDR_REPORT_DB_FACTORY),
 * never MySQL root and never the Go CDR / API account, so both CDR paths can be
 * used at the same time without sharing connections or state.
 */
class cdrreport {

    const MAX_REPORT_EXTENSIONS = 200;
    const MAX_LIVE_EXTENSIONS = 500;
    const MAX_SEARCH_LENGTH = 64;
    const STATEMENT_TIMEOUT_SECONDS = 55;
    const MAX_PHP_CONVERT_BYTES = 16777216;
    const MAX_SOX_CONVERT_BYTES = 104857600;
    const RECORDING_CACHE_TTL = 3600;

    private static $columnCache = array();

    private static $tempTables = array(
        'tmp_call_report_seed',
        'tmp_call_report_ids',
        'tmp_call_report_cdr',
        'tmp_call_report_normalized',
        'tmp_call_report_agents',
        'tmp_call_report_agents_ans',
        'tmp_call_report_logical',
    );

    public static $validStatuses = array('ANSWERED', 'NO ANSWER', 'BUSY', 'FAILED', 'CONGESTION');

    public static function prepareResponse() {
        header('Cache-Control: no-store');
        set_time_limit(60);
    }

    public static function pdo($f3) {
        $factory = $f3->get('CDR_REPORT_DB_FACTORY');
        if (!is_callable($factory)) {
            self::fail(503, 'cdr_report_unavailable',
                'Direct CDR reporting is not provisioned. Run update.sh to create the report database account.');
        }
        try {
            $pdo = $factory();
        } catch (\PDOException $e) {
            $driverCode = isset($e->errorInfo[1]) ? (int)$e->errorInfo[1] : 0;
            if ($driverCode === 0 && preg_match('/\[(\d{4})\]/', $e->getMessage(), $m)) {
                $driverCode = (int)$m[1];
            }
            // 1226: max_user_connections reached; 1040: server connection limit.
            if ($driverCode === 1226 || $driverCode === 1040) {
                header('Retry-After: 5');
                self::fail(429, 'cdr_report_busy', 'Too many concurrent CDR report requests. Retry shortly.');
            }
            error_log('CDR report database connection failed (code ' . $driverCode . ').');
            self::fail(503, 'database_unavailable', 'Unable to retrieve CDR data.');
        }

        // Relaxed sql_mode avoids ONLY_FULL_GROUP_BY differences across Issabel MariaDB/MySQL
        // versions. Statement time caps bound report cost; unsupported variables are ignored.
        $session = array(
            "SET SESSION sql_mode = 'NO_ENGINE_SUBSTITUTION'",
            'SET SESSION max_statement_time = ' . self::STATEMENT_TIMEOUT_SECONDS,
            'SET SESSION max_execution_time = ' . (self::STATEMENT_TIMEOUT_SECONDS * 1000),
        );
        foreach ($session as $sql) {
            try {
                $pdo->exec($sql);
            } catch (\PDOException $e) {
            }
        }
        return $pdo;
    }

    public static function hasColumn(PDO $pdo, $table, $column) {
        $key = $table . '.' . $column;
        if (isset(self::$columnCache[$key])) {
            return self::$columnCache[$key];
        }
        $safeTable = str_replace('`', '', $table);
        $stmt = $pdo->query('SHOW COLUMNS FROM `' . $safeTable . '` LIKE ' . $pdo->quote($column));
        self::$columnCache[$key] = ($stmt && $stmt->fetch()) ? true : false;
        return self::$columnCache[$key];
    }

    public static function req($f3, $key, $default = null) {
        $val = $f3->get('GET.' . $key);
        if ($val === null || $val === false || $val === '' || is_array($val)) {
            return $default;
        }
        return $val;
    }

    /**
     * Returns a list of numeric extensions, or an empty list when any entry is invalid.
     */
    public static function parseExtensions($raw) {
        $list = array_values(array_unique(array_filter(array_map(
            'trim',
            explode(',', (string)$raw)
        ), 'strlen')));
        foreach ($list as $ext) {
            if (!preg_match('/^[0-9]{1,20}$/', $ext)) {
                return array();
            }
        }
        return $list;
    }

    /**
     * Validates shared summary/logs filters. The date range is always bounded so a
     * request can never scan the whole CDR table.
     */
    public static function reportFilters($f3) {
        $extensionList = self::parseExtensions(self::req($f3, 'extensions', ''));
        if (!$extensionList) {
            self::fail(422, 'invalid_extensions', 'At least one valid extension is required.');
        }
        if (count($extensionList) > self::MAX_REPORT_EXTENSIONS) {
            self::fail(422, 'too_many_extensions',
                'At most ' . self::MAX_REPORT_EXTENSIONS . ' extensions may be requested.');
        }

        $maxDays = (int)$f3->get('CDR_REPORT_MAX_DAYS');
        if ($maxDays < 1) {
            $maxDays = security::CDR_REPORT_DEFAULT_MAX_DAYS;
        }

        $dates = array();
        foreach (array('from', 'to') as $name) {
            $value = self::req($f3, $name, null);
            $dates[$name] = null;
            if ($value !== null) {
                $date = DateTime::createFromFormat('!Y-m-d', (string)$value);
                if (!$date || $date->format('Y-m-d') !== $value) {
                    self::fail(422, 'invalid_date', "Invalid {$name} date.");
                }
                $dates[$name] = $date;
            }
        }
        if ($dates['to'] === null) {
            $dates['to'] = new DateTime('today');
        }
        if ($dates['from'] === null) {
            $dates['from'] = clone $dates['to'];
            $dates['from']->modify('-' . ($maxDays - 1) . ' days');
        }
        if ($dates['from'] > $dates['to']) {
            self::fail(422, 'invalid_date_range', 'from must not be after to.');
        }
        $days = (int)$dates['from']->diff($dates['to'])->days + 1;
        if ($days > $maxDays) {
            self::fail(422, 'date_range_too_large', 'Date range may not exceed ' . $maxDays . ' days.');
        }

        $direction = strtolower((string)self::req($f3, 'direction', ''));
        if (!in_array($direction, array('', 'inbound', 'outbound'), true)) {
            $direction = '';
        }
        $status = strtoupper((string)self::req($f3, 'status', ''));
        if (!in_array($status, array_merge(array(''), self::$validStatuses), true)) {
            $status = '';
        }

        $searchRaw = self::req($f3, 'search', null);
        if ($searchRaw === null) {
            $searchRaw = self::req($f3, 'number', '');
        }
        $search = trim((string)$searchRaw);
        if (strlen($search) > self::MAX_SEARCH_LENGTH) {
            self::fail(422, 'invalid_search', 'search may not exceed ' . self::MAX_SEARCH_LENGTH . ' characters.');
        }

        return array(
            'extensions' => $extensionList,
            'from' => $dates['from']->format('Y-m-d'),
            'to' => $dates['to']->format('Y-m-d'),
            'direction' => $direction,
            'status' => $status,
            'search' => $search,
        );
    }

    public static function publicFilters($filters) {
        return array(
            'extensions' => $filters['extensions'],
            'from' => $filters['from'],
            'to' => $filters['to'],
            'direction' => $filters['direction'] !== '' ? $filters['direction'] : null,
            'status' => $filters['status'] !== '' ? $filters['status'] : null,
            'search' => $filters['search'] !== '' ? $filters['search'] : null,
        );
    }

    /**
     * Logical WHERE clause over tmp_call_report_logical for direction/status filters.
     */
    public static function logicalWhere($filters, $prefix) {
        $where = array();
        $params = array();
        if ($filters['direction'] !== '') {
            $where[] = 'normalized_direction = :' . $prefix . '_direction';
            $params[':' . $prefix . '_direction'] = $filters['direction'];
        }
        if ($filters['status'] !== '') {
            $where[] = 'final_status = :' . $prefix . '_status';
            $params[':' . $prefix . '_status'] = $filters['status'];
        }
        return array($where ? ' WHERE ' . implode(' AND ', $where) : '', $params);
    }

    /**
     * Build the shared agent-level report model used by summary and logs.
     *
     * Same logic as call-report-api/report-logical.php, adapted for:
     * - Issabel CDR schemas that may lack linkedid / did / recordingfile
     * - MySQL/MariaDB error 1137 (cannot reopen TEMPORARY table in one statement)
     */
    public static function buildLogicalReport(PDO $pdo, array $extensionList, $from, $to, $search) {
        if (!$extensionList) {
            throw new Exception('At least one valid extension is required.');
        }

        $hasLinkedId = self::hasColumn($pdo, 'cdr', 'linkedid');
        $hasDid = self::hasColumn($pdo, 'cdr', 'did');
        $hasRecording = self::hasColumn($pdo, 'cdr', 'recordingfile');

        $didSelect = $hasDid ? 'did' : "'' AS did";
        $didSelectC = $hasDid ? 'c.did' : "''";
        $recordingSelect = $hasRecording ? 'recordingfile' : "'' AS recordingfile";
        $recordingSelectC = $hasRecording ? 'c.recordingfile' : "''";

        if ($hasLinkedId) {
            $linkedSelect = 'uniqueid, linkedid, COALESCE(NULLIF(linkedid, \'\'), uniqueid) AS report_linkedid';
            $linkedSelectC = 'c.uniqueid, c.linkedid, COALESCE(NULLIF(c.linkedid, \'\'), c.uniqueid)';
            $linkedJoin = 'COALESCE(NULLIF(c.linkedid, \'\'), c.uniqueid)';
        } else {
            $linkedSelect = 'uniqueid, uniqueid AS linkedid, uniqueid AS report_linkedid';
            $linkedSelectC = 'c.uniqueid, c.uniqueid, c.uniqueid';
            $linkedJoin = 'c.uniqueid';
        }

        $extensionSql = implode(',', array_map(function ($extension) use ($pdo) {
            return $pdo->quote((string)$extension);
        }, $extensionList));

        $channelExtension = "
            CASE
                WHEN channel REGEXP '^(SIP|PJSIP)/[0-9]+-'
                THEN SUBSTRING_INDEX(SUBSTRING_INDEX(channel, '/', -1), '-', 1)
                ELSE NULL
            END
        ";
        $dstChannelExtension = "
            CASE
                WHEN dstchannel REGEXP '^(SIP|PJSIP)/[0-9]+-'
                THEN SUBSTRING_INDEX(SUBSTRING_INDEX(dstchannel, '/', -1), '-', 1)
                ELSE NULL
            END
        ";

        $toExclusive = new DateTime($to);
        $toExclusive->modify('+1 day');
        $dateWhereSql = 'calldate >= :logical_from AND calldate < :logical_to';
        $dateParams = array(
            ':logical_from' => $from . ' 00:00:00',
            ':logical_to' => $toExclusive->format('Y-m-d') . ' 00:00:00',
        );

        $extensionMatch = "(
            src IN ({$extensionSql})
            OR dst IN ({$extensionSql})
            OR (
                channel REGEXP '^(SIP|PJSIP)/[0-9]+-'
                AND ({$channelExtension}) IN ({$extensionSql})
            )
            OR (
                dstchannel REGEXP '^(SIP|PJSIP)/[0-9]+-'
                AND ({$dstChannelExtension}) IN ({$extensionSql})
            )
        )";

        self::dropTempTables($pdo);

        $stmt = $pdo->prepare("
            CREATE TEMPORARY TABLE tmp_call_report_seed
            ENGINE=InnoDB
            AS
            SELECT
                calldate, src, dst, {$didSelect}, channel, dstchannel,
                duration, billsec, disposition, {$recordingSelect},
                {$linkedSelect},
                ({$channelExtension}) AS channel_extension,
                ({$dstChannelExtension}) AS dstchannel_extension
            FROM cdr
            WHERE {$dateWhereSql} AND {$extensionMatch}
        ");
        $stmt->execute($dateParams);

        $pdo->exec("CREATE TEMPORARY TABLE tmp_call_report_ids
            ENGINE=InnoDB
            AS
            SELECT DISTINCT report_linkedid
            FROM tmp_call_report_seed
            WHERE report_linkedid IS NOT NULL
              AND report_linkedid <> ''");
        try {
            $pdo->exec('ALTER TABLE tmp_call_report_ids ADD PRIMARY KEY (report_linkedid)');
        } catch (Exception $e) {
        }

        $pdo->exec("CREATE TEMPORARY TABLE tmp_call_report_cdr
            ENGINE=InnoDB
            AS
            SELECT * FROM tmp_call_report_seed");

        // Sibling pull only useful when linkedid exists (multi-leg calls).
        if ($hasLinkedId) {
            $stmt = $pdo->prepare("
                INSERT INTO tmp_call_report_cdr
                SELECT
                    c.calldate, c.src, c.dst, {$didSelectC}, c.channel, c.dstchannel,
                    c.duration, c.billsec, c.disposition, {$recordingSelectC},
                    {$linkedSelectC},
                    ({$channelExtension}),
                    ({$dstChannelExtension})
                FROM cdr c
                INNER JOIN tmp_call_report_ids i
                    ON i.report_linkedid = {$linkedJoin}
                WHERE {$dateWhereSql}
            ");
            $stmt->execute($dateParams);
        }

        try {
            $pdo->exec("ALTER TABLE tmp_call_report_cdr
                ADD INDEX idx_report_linkedid (report_linkedid),
                ADD INDEX idx_report_calldate (calldate)");
        } catch (Exception $e) {
        }

        $statusExpression = "
            CASE
                WHEN UPPER(TRIM(disposition)) = 'ANSWERED' THEN 'ANSWERED'
                WHEN UPPER(TRIM(disposition)) = 'BUSY' THEN 'BUSY'
                WHEN UPPER(TRIM(disposition)) IN ('NO ANSWER', 'NOANSWER') THEN 'NO ANSWER'
                WHEN UPPER(TRIM(disposition)) = 'FAILED' THEN 'FAILED'
                WHEN UPPER(TRIM(disposition)) = 'CONGESTION' THEN 'CONGESTION'
                ELSE 'CONGESTION'
            END
        ";

        // MySQL/MariaDB cannot reopen the same TEMPORARY table in one statement
        // (error 1137). Build normalized with separate inserts.
        $pdo->exec("CREATE TEMPORARY TABLE tmp_call_report_normalized
            ENGINE=InnoDB
            AS
            SELECT
                report_linkedid AS normalized_linkedid,
                src AS normalized_extension,
                'outbound' AS normalized_direction,
                dst AS normalized_number,
                calldate, duration, billsec, recordingfile,
                did, channel, dstchannel, uniqueid,
                {$statusExpression} AS normalized_status
            FROM tmp_call_report_cdr
            WHERE src IN ({$extensionSql})");

        $pdo->exec("INSERT INTO tmp_call_report_normalized
            SELECT
                report_linkedid, dst, 'inbound', src,
                calldate, duration, billsec, recordingfile,
                did, channel, dstchannel, uniqueid,
                {$statusExpression}
            FROM tmp_call_report_cdr
            WHERE dst IN ({$extensionSql})");

        $pdo->exec("INSERT INTO tmp_call_report_normalized
            SELECT
                report_linkedid, channel_extension, 'outbound', dst,
                calldate, duration, billsec, recordingfile,
                did, channel, dstchannel, uniqueid,
                {$statusExpression}
            FROM tmp_call_report_cdr
            WHERE channel_extension IS NOT NULL");

        $pdo->exec("INSERT INTO tmp_call_report_normalized
            SELECT
                report_linkedid, dstchannel_extension, 'inbound', src,
                calldate, duration, billsec, recordingfile,
                did, channel, dstchannel, uniqueid,
                {$statusExpression}
            FROM tmp_call_report_cdr
            WHERE dstchannel_extension IS NOT NULL");

        $pdo->exec("CREATE TEMPORARY TABLE tmp_call_report_agents
            ENGINE=InnoDB
            AS
            SELECT
                normalized_linkedid,
                normalized_extension,
                normalized_direction,
                MIN(calldate) AS min_calldate,
                MAX(calldate) AS max_calldate,
                MAX(duration) AS max_duration,
                MAX(billsec) AS max_billsec,
                MAX(CASE WHEN normalized_status = 'ANSWERED' THEN 1 ELSE 0 END) AS has_answered,
                MAX(CASE WHEN normalized_status = 'BUSY' THEN 1 ELSE 0 END) AS has_busy,
                MAX(CASE WHEN normalized_status = 'NO ANSWER' THEN 1 ELSE 0 END) AS has_no_answer,
                MAX(CASE WHEN normalized_status = 'FAILED' THEN 1 ELSE 0 END) AS has_failed,
                MAX(CASE WHEN normalized_status = 'CONGESTION' THEN 1 ELSE 0 END) AS has_congestion,
                MAX(CASE WHEN recordingfile IS NOT NULL AND recordingfile <> '' THEN 1 ELSE 0 END) AS has_recording
            FROM tmp_call_report_normalized
            WHERE normalized_linkedid IS NOT NULL
              AND normalized_extension IS NOT NULL
            GROUP BY normalized_linkedid, normalized_extension, normalized_direction");

        // Separate physical table so the logical query does not reopen agents (1137).
        $pdo->exec("CREATE TEMPORARY TABLE tmp_call_report_agents_ans
            ENGINE=InnoDB
            AS
            SELECT DISTINCT normalized_linkedid
            FROM tmp_call_report_agents
            WHERE normalized_direction = 'inbound'
              AND has_answered = 1");
        try {
            $pdo->exec('ALTER TABLE tmp_call_report_agents_ans ADD PRIMARY KEY (normalized_linkedid)');
        } catch (Exception $e) {
        }

        $pdo->exec("CREATE TEMPORARY TABLE tmp_call_report_logical
            ENGINE=InnoDB
            AS
            SELECT
                a.normalized_linkedid,
                a.normalized_extension,
                a.normalized_direction,
                a.min_calldate,
                a.max_calldate,
                a.max_duration,
                a.max_billsec,
                GREATEST(COALESCE(a.max_duration, 0) - COALESCE(a.max_billsec, 0), 0) AS ring_time,
                a.has_recording,
                CASE
                    WHEN a.has_answered = 1 THEN 'ANSWERED'
                    WHEN a.has_busy = 1 THEN 'BUSY'
                    WHEN a.has_no_answer = 1 THEN 'NO ANSWER'
                    WHEN a.has_failed = 1 THEN 'FAILED'
                    ELSE 'CONGESTION'
                END AS final_status
            FROM tmp_call_report_agents a
            WHERE a.normalized_extension IN ({$extensionSql})
              AND (
                  a.normalized_direction = 'outbound'
                  OR NOT EXISTS (
                      SELECT 1
                      FROM tmp_call_report_agents_ans answered
                      WHERE answered.normalized_linkedid = a.normalized_linkedid
                  )
                  OR a.has_answered = 1
              )");

        try {
            $pdo->exec("ALTER TABLE tmp_call_report_normalized
                ADD INDEX idx_report_normalized_key
                    (normalized_linkedid, normalized_extension, normalized_direction),
                ADD INDEX idx_report_normalized_number (normalized_number)");
            $pdo->exec("ALTER TABLE tmp_call_report_logical
                ADD INDEX idx_report_logical_key
                    (normalized_linkedid, normalized_extension, normalized_direction),
                ADD INDEX idx_report_logical_status (final_status),
                ADD INDEX idx_report_logical_date (min_calldate)");
        } catch (Exception $e) {
        }

        if ($search !== null && trim((string)$search) !== '') {
            $stmt = $pdo->prepare("DELETE l
                FROM tmp_call_report_logical l
                WHERE NOT EXISTS (
                    SELECT 1
                    FROM tmp_call_report_normalized n
                    WHERE n.normalized_linkedid = l.normalized_linkedid
                      AND n.normalized_extension = l.normalized_extension
                      AND n.normalized_direction = l.normalized_direction
                      AND n.normalized_number LIKE :logical_search
                )");
            $stmt->execute(array(
                ':logical_search' => '%' . addcslashes(trim((string)$search), '\\%_') . '%',
            ));
        }

        return array(
            'logical_table' => 'tmp_call_report_logical',
            'normalized_table' => 'tmp_call_report_normalized',
            'has_linkedid' => $hasLinkedId,
        );
    }

    public static function dropTempTables(PDO $pdo) {
        foreach (self::$tempTables as $table) {
            try {
                $pdo->exec('DROP TEMPORARY TABLE IF EXISTS ' . $table);
            } catch (Exception $e) {
            }
        }
    }

    /**
     * Asterisk uniqueid/linkedid values end in "<epoch>.<sequence>", optionally prefixed
     * by a system name. Returns the epoch, or null when the value is not an Asterisk id.
     */
    public static function linkedidEpoch($id) {
        if (!is_string($id) || strlen($id) > 64) {
            return null;
        }
        if (!preg_match('/^(?:[A-Za-z0-9_.-]+-)?([0-9]{9,11})\.[0-9]{1,10}$/', $id, $m)) {
            return null;
        }
        return (int)$m[1];
    }

    /**
     * Resolves a CDR recordingfile value to a real file strictly inside the recording directory.
     */
    public static function resolveRecording($baseDir, $recordingFile, $calldate) {
        $basePath = realpath($baseDir);
        if ($basePath === false || !is_dir($basePath)) {
            return null;
        }
        $recordingFile = str_replace(array("\0", '\\'), array('', '/'), trim((string)$recordingFile));
        $name = basename($recordingFile);
        if ($name === '' || $name[0] === '.' || !preg_match('/^[A-Za-z0-9._+@=,-]{1,200}$/', $name)) {
            return null;
        }
        $ext = strtolower(pathinfo($name, PATHINFO_EXTENSION));
        if (!in_array($ext, array('wav', 'gsm', 'mp3', 'ogg'), true)) {
            return null;
        }

        $candidates = array();
        if (strpos($recordingFile, '/') !== false) {
            $relative = $recordingFile;
            if (strpos($relative, $basePath . '/') === 0) {
                $relative = substr($relative, strlen($basePath) + 1);
            } elseif (strpos($relative, rtrim($baseDir, '/') . '/') === 0) {
                $relative = substr($relative, strlen(rtrim($baseDir, '/')) + 1);
            }
            if ($relative !== '' && $relative[0] !== '/' && strpos($relative, '..') === false) {
                $candidates[] = $basePath . '/' . $relative;
            }
        }
        $timestamp = $calldate ? strtotime($calldate) : false;
        if ($timestamp !== false) {
            // Recordings that start before midnight are filed under the call start date;
            // the next day covers mixmonitor paths created after a midnight rollover.
            $candidates[] = $basePath . '/' . date('Y/m/d', $timestamp) . '/' . $name;
            $candidates[] = $basePath . '/' . date('Y/m/d', $timestamp + 86400) . '/' . $name;
        }
        $candidates[] = $basePath . '/' . $name;

        foreach ($candidates as $candidate) {
            if (!is_file($candidate)) {
                continue;
            }
            $resolved = realpath($candidate);
            if ($resolved !== false && strpos($resolved, $basePath . '/') === 0 && is_file($resolved)) {
                return array('path' => $resolved, 'name' => $name);
            }
        }
        return null;
    }

    /**
     * Convert Asterisk GSM/μ-law/A-law recordings to browser-playable 16-bit PCM WAV.
     * Returns a cached converted path, or null when the original should be streamed.
     */
    public static function browserWav($sourcePath) {
        $size = @filesize($sourcePath);
        $mtime = @filemtime($sourcePath);
        if ($size === false || $mtime === false || $size > self::MAX_SOX_CONVERT_BYTES) {
            return null;
        }
        $cacheDir = self::recordingCacheDir();
        if ($cacheDir === null) {
            return null;
        }
        self::pruneRecordingCache($cacheDir);

        $cached = $cacheDir . '/' . sha1($sourcePath . '|' . $mtime . '|' . $size) . '.wav';
        if (is_file($cached) && !is_link($cached) && filesize($cached) > 44) {
            @touch($cached);
            return $cached;
        }

        $tmp = @tempnam($cacheDir, 'conv_');
        if ($tmp === false) {
            return null;
        }
        $ok = false;
        $ext = strtolower(pathinfo($sourcePath, PATHINFO_EXTENSION));

        if ($ext === 'wav' && $size <= self::MAX_PHP_CONVERT_BYTES) {
            $body = @file_get_contents($sourcePath);
            if ($body !== false && $body !== '') {
                $pcm = self::wavTelephonyToPcm($body);
                if ($pcm === $body) {
                    // Already 16-bit PCM and browser-playable: stream the original.
                    @unlink($tmp);
                    return null;
                }
                unset($body);
                if ($pcm !== null) {
                    $ok = file_put_contents($tmp, $pcm) !== false;
                }
            }
        }

        if (!$ok) {
            $ok = self::soxToPcmWav($sourcePath, $tmp);
        }

        if (!$ok || !is_file($tmp) || filesize($tmp) <= 44) {
            @unlink($tmp);
            return null;
        }
        @chmod($tmp, 0600);
        if (!@rename($tmp, $cached)) {
            @unlink($tmp);
            return null;
        }
        return $cached;
    }

    private static function recordingCacheDir() {
        $uid = function_exists('posix_geteuid') ? posix_geteuid() : null;
        $dir = rtrim(sys_get_temp_dir(), '/') . '/automasapi-recordings' . ($uid !== null ? '-' . $uid : '');
        if (!is_dir($dir) && !@mkdir($dir, 0700)) {
            return null;
        }
        clearstatcache(true, $dir);
        if (is_link($dir) || !is_dir($dir)) {
            return null;
        }
        if ($uid !== null && @fileowner($dir) !== $uid) {
            return null;
        }
        if ((@fileperms($dir) & 0077) !== 0) {
            @chmod($dir, 0700);
        }
        return $dir;
    }

    private static function pruneRecordingCache($dir) {
        if (mt_rand(1, 20) !== 1) {
            return;
        }
        $cutoff = time() - self::RECORDING_CACHE_TTL;
        foreach ((array)glob($dir . '/*') as $file) {
            if (is_file($file) && @filemtime($file) < $cutoff) {
                @unlink($file);
            }
        }
    }

    private static function soxToPcmWav($sourcePath, $outPath) {
        $sox = null;
        foreach (array('/usr/bin/sox', '/usr/local/bin/sox') as $candidate) {
            if (is_executable($candidate)) {
                $sox = $candidate;
                break;
            }
        }
        if ($sox === null) {
            return false;
        }
        $cmd = escapeshellarg($sox) . ' ' . escapeshellarg($sourcePath)
            . ' -t wav -e signed-integer -b 16 -r 8000 -c 1 ' . escapeshellarg($outPath)
            . ' 2>/dev/null';
        $output = array();
        $code = 1;
        exec($cmd, $output, $code);
        return $code === 0;
    }

    /**
     * Convert μ-law (7) / A-law (6) / 8-bit PCM WAV to 16-bit PCM WAV.
     * Returns null for GSM WAV or non-WAV payloads.
     */
    public static function wavTelephonyToPcm($body) {
        if (strlen($body) < 44 || substr($body, 0, 4) !== 'RIFF' || substr($body, 8, 4) !== 'WAVE') {
            return null;
        }

        $offset = 12;
        $len = strlen($body);
        $fmt = null;
        $dataOffset = null;
        $dataSize = null;

        while ($offset + 8 <= $len) {
            $chunkId = substr($body, $offset, 4);
            $chunkSizeArr = unpack('V', substr($body, $offset + 4, 4));
            $chunkSize = $chunkSizeArr[1];
            $chunkDataAt = $offset + 8;

            if ($chunkId === 'fmt ' && $chunkSize >= 16 && $chunkDataAt + 16 <= $len) {
                $fmt = unpack(
                    'vaudio_format/vchannels/Vsample_rate/Vbyte_rate/vblock_align/vbits_per_sample',
                    substr($body, $chunkDataAt, 16)
                );
            }
            if ($chunkId === 'data') {
                $dataOffset = $chunkDataAt;
                $dataSize = $chunkSize;
                break;
            }
            $offset = $chunkDataAt + $chunkSize + ($chunkSize % 2);
        }

        if ($fmt === null || $dataOffset === null || $dataSize === null) {
            return null;
        }

        $format = (int)$fmt['audio_format'];
        $channels = max(1, (int)$fmt['channels']);
        $rate = max(1, (int)$fmt['sample_rate']);
        $bits = (int)$fmt['bits_per_sample'];

        if ($format === 1 && $bits === 16) {
            return $body;
        }

        $map = array();
        if ($format === 1 && $bits === 8) {
            for ($i = 0; $i < 256; $i++) {
                $map[chr($i)] = pack('v', (($i - 128) << 8) & 0xFFFF);
            }
        } elseif ($format === 7 || $format === 6) {
            for ($i = 0; $i < 256; $i++) {
                $sample = ($format === 7) ? self::ulawToLinear($i) : self::alawToLinear($i);
                $map[chr($i)] = pack('v', $sample & 0xFFFF);
            }
        } else {
            return null;
        }

        $data = substr($body, $dataOffset, min($dataSize, $len - $dataOffset));
        $pcm = strtr($data, $map);
        unset($data);

        $bitsPerSample = 16;
        $blockAlign = $channels * ($bitsPerSample / 8);
        $byteRate = $rate * $blockAlign;
        $dataSizeOut = strlen($pcm);
        $fmtChunkSize = 16;
        $riffChunkSize = 4 + (8 + $fmtChunkSize) + (8 + $dataSizeOut);

        return 'RIFF' . pack('V', $riffChunkSize) . 'WAVE'
            . 'fmt ' . pack('V', $fmtChunkSize)
            . pack('v', 1)
            . pack('v', $channels)
            . pack('V', $rate)
            . pack('V', $byteRate)
            . pack('v', $blockAlign)
            . pack('v', $bitsPerSample)
            . 'data' . pack('V', $dataSizeOut)
            . $pcm;
    }

    private static function ulawToLinear($uVal) {
        $uVal = ~$uVal & 0xFF;
        $sign = $uVal & 0x80;
        $exponent = ($uVal >> 4) & 0x07;
        $mantissa = $uVal & 0x0F;
        $sample = (($mantissa << 3) + 0x84) << $exponent;
        $sample -= 0x84;
        return $sign ? -$sample : $sample;
    }

    private static function alawToLinear($aVal) {
        $aVal ^= 0x55;
        $sign = $aVal & 0x80;
        $exponent = ($aVal >> 4) & 0x07;
        $mantissa = $aVal & 0x0F;
        $sample = $exponent === 0
            ? ($mantissa << 4) + 8
            : (($mantissa << 4) + 0x108) << ($exponent - 1);
        return $sign ? -$sample : $sample;
    }

    public static function databaseError(Exception $e) {
        $code = ($e instanceof \PDOException) ? (string)$e->getCode() : 'n/a';
        if ($code === '70100' || stripos($e->getMessage(), 'max_statement_time') !== false
            || stripos($e->getMessage(), 'execution time') !== false) {
            self::fail(503, 'cdr_report_timeout', 'CDR report exceeded the time limit. Narrow the date range or extensions.');
        }
        error_log('CDR report request failed (SQLSTATE ' . $code . ').');
        self::fail(503, 'database_unavailable', 'Unable to retrieve CDR data.');
    }

    public static function respond($payload, $status = 200) {
        http_response_code($status);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode($payload, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
        die();
    }

    /**
     * Error shape keeps the call-report-api "message" field and adds the /cdr "error" object.
     */
    public static function fail($status, $code, $message, $extra = array()) {
        self::respond(array_merge(array(
            'success' => false,
            'message' => $message,
            'error' => array('code' => $code, 'message' => $message),
        ), $extra), $status);
    }
}
