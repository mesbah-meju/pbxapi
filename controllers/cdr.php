<?php

class cdr
{
    const CONTRACT_VERSION = 4;
    const DEFAULT_PAGE_LIMIT = 500;
    const MAX_PAGE_LIMIT = 1000;
    const SCHEMA_CACHE_TTL = 300;
    const SCHEMA_CACHE_KEY_PREFIX = 'pbxapi:cdr:schema:v2:';

    const COLLAPSE_RING_ATTEMPTS = 'ring_attempts';
    const AGGREGATE_LOGICAL_SESSIONS = 'logical_sessions';
    // Identity-only scan used to choose complete sessions for one page. Aggregation itself
    // runs in MariaDB; this scan never returns reporting columns.
    const LOGICAL_SCAN_MULTIPLIER = 24;
    const LOGICAL_SCAN_MAX = 20000;
    const AGENT_CHANNEL_REGEXP = '^(SIP|PJSIP|IAX2)/[0-9]{2,6}-';
    // Repeated rings of one agent are only folded into a representative that started at most
    // this many seconds earlier, which bounds how far tenant assignment validity can drift.
    const RING_ATTEMPT_FOLD_WINDOW_SECONDS = 1800;

    // Columns ring-attempt collapse must read to prove a row redundant.
    private static $ringAttemptColumns = array(
        'calldate', 'channel', 'dstchannel', 'disposition', 'billsec', 'duration',
        'uniqueid', 'linkedid', 'lastapp'
    );

    // Columns that may differ between folded ring rows; they are returned per folded row.
    private static $ringAttemptVaryingColumns = array(
        'calldate', 'duration', 'dstchannel', 'sequence'
    );

    // Columns needed for direction classification, agent-answer evidence, outgoing attempt
    // identification, transfers and tenant attribution. Columns absent from a deployment are
    // reported in missing_columns instead of failing the request.
    private static $reportingColumns = array(
        'calldate', 'clid', 'src', 'dst', 'dcontext', 'channel', 'dstchannel',
        'lastapp', 'lastdata', 'duration', 'billsec', 'disposition', 'amaflags',
        'accountcode', 'uniqueid', 'linkedid', 'sequence', 'peeraccount', 'userfield',
        'did', 'recordingfile', 'cnum', 'cnam', 'outbound_cnum', 'outbound_cnam', 'dst_cnam'
    );

    private static $schemaMemo = array();

    private $pdo;

    private $database = 'asteriskcdrdb';
    private $table = 'cdr';

    public function __construct($f3)
    {
        security::applyCors($f3);
        header('Cache-Control: no-store');

        $auth = new authorize();
        $auth->authorized($f3);

        if ($f3->exists('CDR_DB_NAME') && (string)$f3->get('CDR_DB_NAME') !== '') {
            $this->database = (string)$f3->get('CDR_DB_NAME');
        }

        // Aggregation and retention-window queries can exceed the previous 10s read budget.
        // This limit applies only to CDR handlers.
        set_time_limit(60);
    }

    public function records($f3, $params = array())
    {
        try {
            $schema = $this->inspectSchema($f3);
            if (!$schema['numeric_keyset_pagination_supported']) {
                $this->respondError(
                    409,
                    'unsupported_schema',
                    'CDR table requires a single-column numeric primary key for cursor pagination.',
                    $this->publicSchema($schema)
                );
            }

            $afterId = $this->cursorParameter(
                $f3->get('GET.after_id'),
                $f3->exists('GET.after_id'),
                'after_id',
                $schema
            );
            $limit = $this->limitParameter(
                $f3->get('GET.limit'),
                $f3->exists('GET.limit')
            );
            $projection = $this->projectionParameter(
                $f3->get('GET.fields'),
                $f3->exists('GET.fields')
            );
            $collapse = $this->collapseParameter(
                $f3->get('GET.collapse'),
                $f3->exists('GET.collapse')
            );
            $aggregate = $this->aggregateParameter(
                $f3->get('GET.aggregate'),
                $f3->exists('GET.aggregate')
            );

            if ($aggregate === self::AGGREGATE_LOGICAL_SESSIONS) {
                $this->respondLogicalSessionPage($f3, $schema, $afterId, $limit);
            }

            $primaryKey = $schema['primary_key_column'];
            $selectList = '*';
            $missingColumns = array();
            if ($projection === 'reporting') {
                $reporting = $this->reportingProjection($schema);
                $selectList = $this->quoteColumnList($reporting['columns']);
                $missingColumns = $reporting['missing_columns'];
            }

            $query = 'SELECT ' . $selectList . ' FROM `' . $this->table . '` WHERE `' .
                $primaryKey . '` > ?';
            $values = array($afterId);

            if ($f3->exists('GET.until_id')) {
                $untilId = $this->cursorParameter(
                    $f3->get('GET.until_id'),
                    true,
                    'until_id',
                    $schema
                );
                $query .= ' AND `' . $primaryKey . '` <= ?';
                $values[] = $untilId;
            }

            $query .= ' ORDER BY `' . $primaryKey . '` ASC LIMIT ?';
            $values[] = $limit + 1;

            $statement = $this->database($f3)->prepare($query);
            foreach ($values as $index => $value) {
                $type = $index === count($values) - 1
                    ? \PDO::PARAM_INT
                    : \PDO::PARAM_STR;
                $statement->bindValue($index + 1, $value, $type);
            }
            $statement->execute();

            $records = $statement->fetchAll(\PDO::FETCH_ASSOC);
            $hasMore = count($records) > $limit;
            if ($hasMore) {
                array_pop($records);
            }

            foreach ($records as &$record) {
                $record[$primaryKey] = (string)$record[$primaryKey];
            }
            unset($record);

            // The cursor always advances to the last scanned raw row, never to the last returned
            // representative, so folded rows are never read again and never skipped.
            $scannedCount = count($records);
            $lastScannedId = null;
            $nextCursor = $afterId;
            if ($scannedCount > 0) {
                $lastScannedId = (string)$records[$scannedCount - 1][$primaryKey];
                $nextCursor = $lastScannedId;
            }

            $collapsedCount = 0;
            $collapseApplied = 'none';
            $collapseUnavailable = null;
            if ($collapse === self::COLLAPSE_RING_ATTEMPTS) {
                $unavailable = $this->ringAttemptCollapseUnavailable($schema, $projection);
                if ($unavailable === null) {
                    $collapsed = $this->collapseRingAttempts($records, $primaryKey);
                    $records = $collapsed['records'];
                    $collapsedCount = $collapsed['collapsed_count'];
                    $collapseApplied = self::COLLAPSE_RING_ATTEMPTS;
                } else {
                    $collapseUnavailable = $unavailable;
                }
            }

            $response = array(
                'records' => $records,
                'count' => count($records),
                'next_cursor' => $nextCursor,
                'has_more' => $hasMore,
                'projection' => $projection,
                'scanned_count' => $scannedCount,
                'last_scanned_id' => $lastScannedId
            );
            if ($collapse !== null) {
                $response['collapse'] = $collapseApplied;
                $response['collapsed_count'] = $collapsedCount;
                if ($collapseUnavailable !== null) {
                    $response['collapse_unavailable_reason'] = $collapseUnavailable;
                }
            }
            if ($projection === 'reporting') {
                $response['missing_columns'] = $missingColumns;
            }
            $this->respondSuccess($response);
        } catch (\PDOException $e) {
            $this->databaseError($e);
        }
    }

    public function latest($f3, $params = array())
    {
        try {
            $schema = $this->inspectSchema($f3);
            if (!$schema['numeric_keyset_pagination_supported']) {
                $this->respondError(
                    409,
                    'unsupported_schema',
                    'CDR table requires a single-column numeric primary key for cursor pagination.',
                    $this->publicSchema($schema)
                );
            }

            $query = 'SELECT CAST(MAX(`' . $schema['primary_key_column'] .
                '`) AS CHAR) FROM `' . $this->table . '`';
            $latestId = $this->database($f3)->query($query)->fetchColumn();
            $this->respondSuccess(array(
                'latest_id' => $latestId === false || $latestId === null
                    ? '0'
                    : (string)$latestId
            ));
        } catch (\PDOException $e) {
            $this->databaseError($e);
        }
    }

    /**
     * Resolves the exclusive after_id for the earliest CDR whose calldate is on or after
     * from_date. Uses the calldate index and primary key; never scans by computed session key.
     */
    public function bounds($f3, $params = array())
    {
        try {
            $schema = $this->inspectSchema($f3);
            if (!$schema['numeric_keyset_pagination_supported']) {
                $this->respondError(
                    409,
                    'unsupported_schema',
                    'CDR table requires a single-column numeric primary key for cursor pagination.',
                    $this->publicSchema($schema)
                );
            }
            if (!$this->schemaHasColumn($schema, 'calldate')) {
                $this->respondError(
                    409,
                    'unsupported_schema',
                    'CDR table requires a calldate column to resolve a retention start cursor.'
                );
            }

            $fromDate = $this->fromDateParameter(
                $f3->get('GET.from_date'),
                $f3->exists('GET.from_date')
            );
            $primaryKey = $schema['primary_key_column'];
            $latestQuery = 'SELECT CAST(MAX(`' . $primaryKey . '`) AS CHAR) FROM `' . $this->table . '`';
            $latestId = $this->database($f3)->query($latestQuery)->fetchColumn();
            $latestId = ($latestId === false || $latestId === null || $latestId === '')
                ? '0'
                : (string)$latestId;

            $firstQuery = 'SELECT CAST(MIN(`' . $primaryKey . '`) AS CHAR) FROM `' . $this->table . '` ' .
                'WHERE `calldate` >= ?';
            $statement = $this->database($f3)->prepare($firstQuery);
            $statement->bindValue(1, $fromDate, \PDO::PARAM_STR);
            $statement->execute();
            $firstId = $statement->fetchColumn();
            $firstId = ($firstId === false || $firstId === null) ? '' : trim((string)$firstId);

            $afterId = $latestId;
            if ($firstId !== '') {
                $afterId = $this->exclusiveAfterId($firstId);
            }

            $this->respondSuccess(array(
                'from_date' => $fromDate,
                'first_eligible_id' => $firstId === '' ? null : $firstId,
                'after_id' => $afterId,
                'latest_id' => $latestId
            ));
        } catch (\PDOException $e) {
            $this->databaseError($e);
        }
    }

    public function schema($f3, $params = array())
    {
        try {
            $schema = $this->inspectSchema($f3);
            $publicSchema = $this->publicSchema($schema);

            if (!$schema['numeric_keyset_pagination_supported']) {
                $this->respondError(
                    409,
                    'unsupported_schema',
                    'CDR table requires a single-column numeric primary key for cursor pagination.',
                    $publicSchema
                );
            }

            $reporting = $this->reportingProjection($schema);
            $publicSchema['contract_version'] = self::CONTRACT_VERSION;
            $publicSchema['capabilities'] = array(
                'keyset_pagination',
                'until_id_bound',
                'latest_cursor',
                'date_bounds',
                'reporting_projection',
                'scan_accounting'
            );
            if ($this->ringAttemptCollapseUnavailable($schema, 'all') === null) {
                $publicSchema['capabilities'][] = 'ring_attempt_collapse';
            }
            if ($this->logicalSessionAggregationUnavailable($schema) === null) {
                $publicSchema['capabilities'][] = 'logical_session_aggregation';
            }
            $publicSchema['collapse_modes'] = array(
                self::COLLAPSE_RING_ATTEMPTS => array(
                    'fold_window_seconds' => self::RING_ATTEMPT_FOLD_WINDOW_SECONDS,
                    'varying_columns' => self::$ringAttemptVaryingColumns,
                    'unavailable_reason' => $this->ringAttemptCollapseUnavailable($schema, 'all')
                )
            );
            $publicSchema['aggregate_modes'] = array(
                self::AGGREGATE_LOGICAL_SESSIONS => array(
                    'unavailable_reason' => $this->logicalSessionAggregationUnavailable($schema)
                )
            );
            $publicSchema['default_page_limit'] = self::DEFAULT_PAGE_LIMIT;
            $publicSchema['max_page_limit'] = self::MAX_PAGE_LIMIT;
            $publicSchema['projections'] = array(
                'reporting' => array(
                    'columns' => $reporting['columns'],
                    'missing_columns' => $reporting['missing_columns']
                )
            );

            $this->respondSuccess($publicSchema);
        } catch (\PDOException $e) {
            $this->databaseError($e);
        }
    }

    public function get($f3, $params = array())
    {
        $this->respondError(404, 'not_found', 'Use /cdr/records, /cdr/latest, /cdr/bounds, or /cdr/schema.');
    }

    public function post($f3, $params = array())
    {
        $this->methodNotAllowed();
    }

    public function put($f3, $params = array())
    {
        $this->methodNotAllowed();
    }

    public function delete($f3, $params = array())
    {
        $this->methodNotAllowed();
    }

    /**
     * Drops cached schema metadata after the CDR table structure changes.
     */
    public static function invalidateSchemaCache()
    {
        self::$schemaMemo = array();
        if (self::sharedCacheAvailable()) {
            $f3 = \Base::instance();
            $database = 'asteriskcdrdb';
            if ($f3->exists('CDR_DB_NAME') && (string)$f3->get('CDR_DB_NAME') !== '') {
                $database = (string)$f3->get('CDR_DB_NAME');
            }
            apcu_delete(self::SCHEMA_CACHE_KEY_PREFIX . $database . '.cdr');
        }
    }

    private function database($f3)
    {
        if ($this->pdo === null) {
            $factory = $f3->get('CDR_DB_FACTORY');
            if (!is_callable($factory)) {
                $this->respondError(
                    503,
                    'database_unavailable',
                    'CDR database connection is unavailable.'
                );
            }
            $this->pdo = $factory();
        }

        return $this->pdo;
    }

    private static function sharedCacheAvailable()
    {
        if (!function_exists('apcu_fetch') || !function_exists('apcu_store')) {
            return false;
        }
        if (function_exists('apcu_enabled')) {
            return apcu_enabled();
        }
        return (bool)ini_get('apc.enabled');
    }

    private function schemaCacheKey()
    {
        return self::SCHEMA_CACHE_KEY_PREFIX . $this->database . '.' . $this->table;
    }

    private function inspectSchema($f3)
    {
        $cacheKey = $this->schemaCacheKey();
        if (isset(self::$schemaMemo[$cacheKey])) {
            return self::$schemaMemo[$cacheKey];
        }

        if (self::sharedCacheAvailable()) {
            $found = false;
            $cached = apcu_fetch($cacheKey, $found);
            if ($found && is_array($cached) && isset($cached['columns'])) {
                self::$schemaMemo[$cacheKey] = $cached;
                return $cached;
            }
        }

        $schema = $this->loadSchema($f3);
        self::$schemaMemo[$cacheKey] = $schema;
        if (self::sharedCacheAvailable()) {
            apcu_store($cacheKey, $schema, self::SCHEMA_CACHE_TTL);
        }

        return $schema;
    }

    private function loadSchema($f3)
    {
        $statement = $this->database($f3)->prepare(
            'SELECT COLUMN_NAME, COLUMN_TYPE, COLUMN_KEY ' .
            'FROM information_schema.COLUMNS ' .
            'WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? ' .
            'ORDER BY ORDINAL_POSITION'
        );
        $statement->execute(array($this->database, $this->table));
        $columns = $statement->fetchAll(\PDO::FETCH_ASSOC);

        $engineStatement = $this->database($f3)->prepare(
            'SELECT ENGINE FROM information_schema.TABLES ' .
            'WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ?'
        );
        $engineStatement->execute(array($this->database, $this->table));
        $engine = $engineStatement->fetchColumn();

        $primaryKeys = array();
        foreach ($columns as $column) {
            if ($column['COLUMN_KEY'] === 'PRI') {
                $primaryKeys[] = $column;
            }
        }

        $primaryKey = count($primaryKeys) === 1 ? $primaryKeys[0] : null;
        $type = $primaryKey === null ? null : $primaryKey['COLUMN_TYPE'];
        $supported = $type !== null && preg_match(
            '/^(tinyint|smallint|mediumint|int|integer|bigint)(?:\\(\\d+\\))?(?: unsigned)?$/i',
            $type
        ) === 1;

        $safeColumns = array();
        foreach (array_column($columns, 'COLUMN_NAME') as $columnName) {
            if (security::safeSqlIdent($columnName) !== false) {
                $safeColumns[] = $columnName;
            }
        }
        $pkName = $primaryKey === null ? null : $primaryKey['COLUMN_NAME'];
        if ($pkName !== null && security::safeSqlIdent($pkName) === false) {
            $pkName = null;
            $supported = false;
        }

        return array(
            'columns' => $safeColumns,
            'primary_key_columns' => array_values(array_filter(array_column($primaryKeys, 'COLUMN_NAME'), function ($name) {
                return security::safeSqlIdent($name) !== false;
            })),
            'primary_key_column' => $pkName,
            'primary_key_type' => $type,
            'numeric_keyset_pagination_supported' => $supported,
            'maximum_cursor' => $supported ? $this->maximumCursor($type) : null,
            'table_engine' => $engine === false || $engine === null ? null : (string)$engine
        );
    }

    private function publicSchema($schema)
    {
        return array(
            'database_name' => $this->database,
            'table_name' => $this->table,
            'available_columns' => $schema['columns'],
            'primary_key_column' => $schema['primary_key_column'],
            'primary_key_type' => $schema['primary_key_type'],
            'numeric_keyset_pagination_supported' =>
                $schema['numeric_keyset_pagination_supported'],
            'table_engine' => isset($schema['table_engine']) ? $schema['table_engine'] : null
        );
    }

    private function reportingProjection($schema)
    {
        $available = array();
        foreach ($schema['columns'] as $column) {
            $available[strtolower($column)] = $column;
        }

        $columns = array();
        if ($schema['primary_key_column'] !== null) {
            $columns[] = $schema['primary_key_column'];
        }
        $missing = array();
        foreach (self::$reportingColumns as $column) {
            if (!isset($available[$column])) {
                $missing[] = $column;
                continue;
            }
            if ($available[$column] === $schema['primary_key_column']) {
                continue;
            }
            $columns[] = $available[$column];
        }

        return array('columns' => $columns, 'missing_columns' => $missing);
    }

    private function quoteColumnList($columns)
    {
        $quoted = array();
        foreach ($columns as $column) {
            if (security::safeSqlIdent($column) === false) {
                continue;
            }
            $quoted[] = '`' . $column . '`';
        }
        return implode(', ', $quoted);
    }

    private function maximumCursor($type)
    {
        preg_match('/^(tinyint|smallint|mediumint|int|integer|bigint)/i', $type, $matches);
        $bits = array(
            'tinyint' => 8,
            'smallint' => 16,
            'mediumint' => 24,
            'int' => 32,
            'integer' => 32,
            'bigint' => 64
        );
        $baseType = strtolower($matches[1]);
        $unsigned = stripos($type, 'unsigned') !== false;
        $signedMaximums = array(
            8 => '127',
            16 => '32767',
            24 => '8388607',
            32 => '2147483647',
            64 => '9223372036854775807'
        );
        $unsignedMaximums = array(
            8 => '255',
            16 => '65535',
            24 => '16777215',
            32 => '4294967295',
            64 => '18446744073709551615'
        );

        return $unsigned
            ? $unsignedMaximums[$bits[$baseType]]
            : $signedMaximums[$bits[$baseType]];
    }

    private function fromDateParameter($value, $provided)
    {
        if (!$provided || !is_string($value)) {
            $this->respondError(400, 'invalid_parameter', 'from_date must be YYYY-MM-DD or YYYY-MM-DD HH:MM:SS.');
        }
        $value = trim($value);
        if (preg_match('/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/D', $value) === 1) {
            return $value . ' 00:00:00';
        }
        if (preg_match('/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$/D', $value) === 1) {
            return $value;
        }
        $this->respondError(400, 'invalid_parameter', 'from_date must be YYYY-MM-DD or YYYY-MM-DD HH:MM:SS.');
    }

    private function exclusiveAfterId($firstId)
    {
        $firstId = ltrim(trim((string)$firstId), '0');
        if ($firstId === '' || $firstId === '0') {
            return '0';
        }
        $digits = str_split($firstId);
        $index = count($digits) - 1;
        while ($index >= 0) {
            if ($digits[$index] !== '0') {
                $digits[$index] = (string)(((int)$digits[$index]) - 1);
                break;
            }
            $digits[$index] = '9';
            $index--;
        }
        $afterId = ltrim(implode('', $digits), '0');
        return $afterId === '' ? '0' : $afterId;
    }

    private function cursorParameter($value, $provided, $name, $schema)
    {
        if (!$provided) {
            return '0';
        }

        if (!is_string($value) || preg_match('/^[0-9]{1,20}$/D', $value) !== 1) {
            $this->respondError(400, 'invalid_parameter', $name . ' must be a non-negative decimal integer.');
        }

        $value = ltrim($value, '0');
        $value = $value === '' ? '0' : $value;
        $maximum = $schema['maximum_cursor'];
        if (strlen($value) > strlen($maximum) ||
            (strlen($value) === strlen($maximum) && strcmp($value, $maximum) > 0)) {
            $this->respondError(400, 'invalid_parameter', $name . ' exceeds the CDR primary key range.');
        }

        return $value;
    }

    private function limitParameter($value, $provided)
    {
        if (!$provided) {
            return self::DEFAULT_PAGE_LIMIT;
        }

        if (!is_string($value) || preg_match('/^[0-9]{1,4}$/D', $value) !== 1) {
            $this->respondError(400, 'invalid_parameter', 'limit must be an integer between 1 and 1000.');
        }

        $limit = (int)$value;
        if ($limit < 1 || $limit > self::MAX_PAGE_LIMIT) {
            $this->respondError(400, 'invalid_parameter', 'limit must be an integer between 1 and 1000.');
        }

        return $limit;
    }

    private function projectionParameter($value, $provided)
    {
        if (!$provided) {
            return 'all';
        }
        if (!is_string($value)) {
            $this->respondError(400, 'invalid_parameter', 'fields must be "all" or "reporting".');
        }
        $value = strtolower(trim($value));
        if ($value === '' || $value === 'all') {
            return 'all';
        }
        if ($value === 'reporting') {
            return 'reporting';
        }
        $this->respondError(400, 'invalid_parameter', 'fields must be "all" or "reporting".');
    }

    private function collapseParameter($value, $provided)
    {
        if (!$provided) {
            return null;
        }
        if (!is_string($value)) {
            $this->respondError(400, 'invalid_parameter', 'collapse must be "none" or "ring_attempts".');
        }
        $value = strtolower(trim($value));
        if ($value === '' || $value === 'none') {
            return 'none';
        }
        if ($value === self::COLLAPSE_RING_ATTEMPTS) {
            return self::COLLAPSE_RING_ATTEMPTS;
        }
        $this->respondError(400, 'invalid_parameter', 'collapse must be "none" or "ring_attempts".');
    }

    private function aggregateParameter($value, $provided)
    {
        if (!$provided) {
            return null;
        }
        if (!is_string($value)) {
            $this->respondError(400, 'invalid_parameter', 'aggregate must be "none" or "logical_sessions".');
        }
        $value = strtolower(trim($value));
        if ($value === '' || $value === 'none') {
            return 'none';
        }
        if ($value === self::AGGREGATE_LOGICAL_SESSIONS) {
            return self::AGGREGATE_LOGICAL_SESSIONS;
        }
        $this->respondError(400, 'invalid_parameter', 'aggregate must be "none" or "logical_sessions".');
    }

    private function logicalSessionAggregationUnavailable($schema)
    {
        if ($schema['primary_key_column'] === null) {
            return 'no_primary_key';
        }
        $available = array();
        foreach ($schema['columns'] as $column) {
            $available[strtolower($column)] = true;
        }
        $required = array(
            'calldate', 'src', 'dst', 'channel', 'dstchannel', 'lastapp', 'lastdata',
            'duration', 'billsec', 'disposition', 'uniqueid', 'linkedid'
        );
        $missing = array();
        foreach ($required as $column) {
            if (!isset($available[$column])) {
                $missing[] = $column;
            }
        }
        if (count($missing) > 0) {
            return 'missing_columns:' . implode(',', $missing);
        }
        return null;
    }

    /**
     * Returns one page of logical calls aggregated in MariaDB. Incoming sessions collapse
     * by linkedid; genuine outgoing attempts collapse by uniqueid. Raw CDR rows are never
     * transferred. Sessions are never split across pages.
     */
    private function respondLogicalSessionPage($f3, $schema, $afterId, $limit)
    {
        $unavailable = $this->logicalSessionAggregationUnavailable($schema);
        if ($unavailable !== null) {
            $this->respondError(
                409,
                'aggregation_unavailable',
                'Logical session aggregation cannot run on this CDR table: ' . $unavailable
            );
        }

        $untilId = null;
        if ($f3->exists('GET.until_id')) {
            $untilId = $this->cursorParameter(
                $f3->get('GET.until_id'),
                true,
                'until_id',
                $schema
            );
        }

        $page = $this->selectClosedLogicalSessions($f3, $schema, $afterId, $untilId, $limit);
        if (count($page['session_keys']) === 0) {
            $this->respondSuccess(array(
                'records' => array(),
                'count' => 0,
                'next_cursor' => $afterId,
                'has_more' => !empty($page['has_more']),
                'projection' => 'reporting',
                'aggregate' => self::AGGREGATE_LOGICAL_SESSIONS,
                'scanned_count' => 0,
                'last_scanned_id' => null,
                'collapsed_count' => 0,
                'logical_count' => 0
            ));
        }

        $records = $this->aggregateSelectedSessions(
            $f3,
            $schema,
            $page['session_keys'],
            $untilId
        );

        $scannedCount = (int)$page['scanned_count'];
        if ($scannedCount < count($records)) {
            $scannedCount = count($records);
        }
        $collapsedCount = $scannedCount - count($records);
        if ($collapsedCount < 0) {
            $collapsedCount = 0;
        }

        $this->respondSuccess(array(
            'records' => $records,
            'count' => count($records),
            'next_cursor' => $page['last_scanned_id'],
            'has_more' => $page['has_more'],
            'projection' => 'reporting',
            'aggregate' => self::AGGREGATE_LOGICAL_SESSIONS,
            'scanned_count' => $scannedCount,
            'last_scanned_id' => $page['last_scanned_id'],
            'collapsed_count' => $collapsedCount,
            'logical_count' => count($records)
        ));
    }

    /**
     * Chooses complete logical sessions after the cursor. Identity rows are read with
     * primary-key pagination. Session members are resolved later by linkedid/uniqueid/id.
     * The returned cursor is the last raw id of a closed range: every session in that
     * range is included in full, so pages never skip or split a session.
     */
    private function selectClosedLogicalSessions($f3, $schema, $afterId, $untilId, $limit)
    {
        $seedLimit = $limit * self::LOGICAL_SCAN_MULTIPLIER;
        if ($seedLimit < $limit) {
            $seedLimit = $limit;
        }
        if ($seedLimit > self::LOGICAL_SCAN_MAX) {
            $seedLimit = self::LOGICAL_SCAN_MAX;
        }

        $window = $this->scanIdentityRows($f3, $schema, $afterId, $untilId, $seedLimit, null);
        if (count($window) === 0) {
            return array(
                'session_keys' => array(),
                'last_scanned_id' => null,
                'scanned_count' => 0,
                'has_more' => false
            );
        }

        $seedKeys = array();
        foreach ($window as $row) {
            if (!isset($seedKeys[$row['session_key']])) {
                if (count($seedKeys) >= $limit) {
                    break;
                }
                $seedKeys[$row['session_key']] = true;
            }
        }

        $selected = $seedKeys;
        $memberMax = $this->maxMemberIdForSessions($f3, $schema, array_keys($selected), $untilId);
        $scanned = $window;
        $scannedEnd = $window[count($window) - 1]['id'];
        $guard = 0;

        while ($guard < 64) {
            $guard++;
            if ($memberMax !== null && $this->compareCursorIds($scannedEnd, $memberMax) < 0) {
                $more = $this->scanIdentityRange($f3, $schema, $scannedEnd, $untilId, $memberMax);
                if (count($more) === 0) {
                    break;
                }
                foreach ($more as $row) {
                    $scanned[] = $row;
                }
                $scannedEnd = $scanned[count($scanned) - 1]['id'];
            }

            $needed = array();
            foreach ($scanned as $row) {
                if ($memberMax !== null && $this->compareCursorIds($row['id'], $memberMax) > 0) {
                    break;
                }
                $needed[$row['session_key']] = true;
            }

            $missing = array();
            foreach ($needed as $key => $unused) {
                if (!isset($selected[$key])) {
                    $missing[] = $key;
                    $selected[$key] = true;
                }
            }
            if (count($missing) > 0) {
                $extraMax = $this->maxMemberIdForSessions($f3, $schema, $missing, $untilId);
                if ($extraMax !== null && ($memberMax === null || $this->compareCursorIds($extraMax, $memberMax) > 0)) {
                    $memberMax = $extraMax;
                }
                continue;
            }

            if ($memberMax !== null && $this->compareCursorIds($scannedEnd, $memberMax) >= 0) {
                break;
            }
            if ($memberMax === null) {
                break;
            }
        }

        $closed = $this->closedSessionPrefix($f3, $schema, $scanned, $selected, $untilId);
        if (count($closed['session_keys']) === 0) {
            // The first session is still open inside the scanned prefix. Fetch that
            // session by index and close every session that shares its id span.
            $firstKey = $window[0]['session_key'];
            $firstMax = $this->maxMemberIdForSessions($f3, $schema, array($firstKey), $untilId);
            if ($firstMax !== null) {
                $span = $this->scanIdentityRange($f3, $schema, $afterId, $untilId, $firstMax);
                $spanKeys = array($firstKey => true);
                foreach ($span as $row) {
                    $spanKeys[$row['session_key']] = true;
                }
                $spanMax = $this->maxMemberIdForSessions($f3, $schema, array_keys($spanKeys), $untilId);
                if ($spanMax !== null && $this->compareCursorIds($spanMax, $firstMax) > 0) {
                    $span = $this->scanIdentityRange($f3, $schema, $afterId, $untilId, $spanMax);
                    foreach ($span as $row) {
                        $spanKeys[$row['session_key']] = true;
                    }
                }
                $closed = $this->closedSessionPrefix($f3, $schema, $span, $spanKeys, $untilId);
            }
        }

        $lastScannedId = $closed['last_scanned_id'];
        $hasMore = false;
        if ($lastScannedId !== null) {
            $hasMore = $this->hasRowsAfter($f3, $schema, $lastScannedId, $untilId);
        } elseif (count($window) > 0) {
            // An unclosed prefix must not look like end-of-source: callers would otherwise
            // complete historical sync while eligible rows remain after the cursor.
            $hasMore = $this->hasRowsAfter($f3, $schema, $afterId, $untilId);
        }

        return array(
            'session_keys' => $closed['session_keys'],
            'last_scanned_id' => $lastScannedId,
            'scanned_count' => $closed['scanned_count'],
            'has_more' => $hasMore
        );
    }

    private function closedSessionPrefix($f3, $schema, $scanned, $selected, $untilId)
    {
        $ordered = array();
        $seen = array();
        foreach ($scanned as $row) {
            if (!isset($selected[$row['session_key']])) {
                break;
            }
            if (!isset($seen[$row['session_key']])) {
                $seen[$row['session_key']] = true;
                $ordered[] = $row['session_key'];
            }
        }
        $maxByKey = $this->maxMemberIdsBySession($f3, $schema, $ordered, $untilId);

        $keysInOrder = array();
        $prefixKeys = array();
        $lastClosedId = null;
        $closedCount = 0;
        $runningKeys = array();
        $runningCount = 0;
        $runningMax = null;

        foreach ($scanned as $row) {
            if (!isset($selected[$row['session_key']])) {
                break;
            }
            $runningCount++;
            if (!isset($runningKeys[$row['session_key']])) {
                $runningKeys[$row['session_key']] = true;
                $keysInOrder[] = $row['session_key'];
                if (isset($maxByKey[$row['session_key']])) {
                    $keyMax = $maxByKey[$row['session_key']];
                    if ($runningMax === null || $this->compareCursorIds($keyMax, $runningMax) > 0) {
                        $runningMax = $keyMax;
                    }
                }
            }
            if ($runningMax !== null && $this->compareCursorIds($runningMax, $row['id']) <= 0) {
                $prefixKeys = $keysInOrder;
                $lastClosedId = $row['id'];
                $closedCount = $runningCount;
            }
        }

        return array(
            'session_keys' => $prefixKeys,
            'last_scanned_id' => $lastClosedId,
            'scanned_count' => $closedCount
        );
    }

    private function sessionKeyFromIdentity($row, $primaryKey)
    {
        $linked = isset($row['linkedid']) ? trim((string)$row['linkedid']) : '';
        if ($linked !== '') {
            return $linked;
        }
        $unique = isset($row['uniqueid']) ? trim((string)$row['uniqueid']) : '';
        if ($unique !== '') {
            return $unique;
        }
        if (isset($row['id']) && trim((string)$row['id']) !== '') {
            return trim((string)$row['id']);
        }
        return isset($row[$primaryKey]) ? trim((string)$row[$primaryKey]) : '';
    }

    private function compareCursorIds($left, $right)
    {
        $left = ltrim(trim((string)$left), '0');
        $right = ltrim(trim((string)$right), '0');
        if ($left === '') {
            $left = '0';
        }
        if ($right === '') {
            $right = '0';
        }
        if (strlen($left) !== strlen($right)) {
            return strlen($left) < strlen($right) ? -1 : 1;
        }
        if ($left === $right) {
            return 0;
        }
        return $left < $right ? -1 : 1;
    }

    private function scanIdentityRange($f3, $schema, $afterId, $untilId, $maxId)
    {
        $rows = array();
        $cursor = $afterId;
        while (true) {
            $chunk = $this->scanIdentityRows($f3, $schema, $cursor, $untilId, 2000, $maxId);
            if (count($chunk) === 0) {
                break;
            }
            foreach ($chunk as $row) {
                $rows[] = $row;
            }
            $cursor = $chunk[count($chunk) - 1]['id'];
            if (count($chunk) < 2000) {
                break;
            }
        }
        return $rows;
    }

    private function scanIdentityRows($f3, $schema, $afterId, $untilId, $scanLimit, $maxId)
    {
        $primaryKey = $schema['primary_key_column'];
        $query = 'SELECT CAST(`' . $primaryKey . '` AS CHAR) AS id, `linkedid`, `uniqueid` ' .
            'FROM `' . $this->table . '` WHERE `' . $primaryKey . '` > ?';
        $values = array($afterId);
        if ($untilId !== null) {
            $query .= ' AND `' . $primaryKey . '` <= ?';
            $values[] = $untilId;
        }
        if ($maxId !== null) {
            $query .= ' AND `' . $primaryKey . '` <= ?';
            $values[] = $maxId;
        }
        $query .= ' ORDER BY `' . $primaryKey . '` ASC LIMIT ?';
        $values[] = $scanLimit;

        $statement = $this->database($f3)->prepare($query);
        foreach ($values as $index => $value) {
            $type = $index === count($values) - 1 ? \PDO::PARAM_INT : \PDO::PARAM_STR;
            $statement->bindValue($index + 1, $value, $type);
        }
        $statement->execute();
        $rows = $statement->fetchAll(\PDO::FETCH_ASSOC);
        foreach ($rows as &$row) {
            $row['session_key'] = $this->sessionKeyFromIdentity($row, $primaryKey);
        }
        unset($row);
        return $rows;
    }

    private function maxMemberIdForSessions($f3, $schema, $sessionKeys, $untilId)
    {
        $maxByKey = $this->maxMemberIdsBySession($f3, $schema, $sessionKeys, $untilId);
        $maxId = null;
        foreach ($maxByKey as $id) {
            if ($maxId === null || $this->compareCursorIds($id, $maxId) > 0) {
                $maxId = $id;
            }
        }
        return $maxId;
    }

    private function maxMemberIdsBySession($f3, $schema, $sessionKeys, $untilId)
    {
        $maxByKey = array();
        if (count($sessionKeys) === 0) {
            return $maxByKey;
        }

        $primaryKey = $schema['primary_key_column'];
        $placeholders = implode(',', array_fill(0, count($sessionKeys), '?'));
        $untilSql = $this->untilIdSql($primaryKey, $untilId);

        $linkedQuery = 'SELECT `linkedid` AS session_key, CAST(MAX(`' . $primaryKey . '`) AS CHAR) AS max_id ' .
            'FROM `' . $this->table . '` WHERE `linkedid` IN (' . $placeholders . ')' . $untilSql .
            ' GROUP BY `linkedid`';
        $linkedValues = $sessionKeys;
        if ($untilId !== null) {
            $linkedValues[] = $untilId;
        }
        foreach ($this->fetchAssoc($f3, $linkedQuery, $linkedValues) as $row) {
            $key = trim((string)$row['session_key']);
            if ($key !== '') {
                $maxByKey[$key] = (string)$row['max_id'];
            }
        }

        $uniqueQuery = 'SELECT `uniqueid` AS session_key, CAST(MAX(`' . $primaryKey . '`) AS CHAR) AS max_id ' .
            'FROM `' . $this->table . '` WHERE (`linkedid` IS NULL OR `linkedid` = \'\') ' .
            'AND `uniqueid` IN (' . $placeholders . ')' . $untilSql .
            ' GROUP BY `uniqueid`';
        $uniqueValues = $sessionKeys;
        if ($untilId !== null) {
            $uniqueValues[] = $untilId;
        }
        foreach ($this->fetchAssoc($f3, $uniqueQuery, $uniqueValues) as $row) {
            $key = trim((string)$row['session_key']);
            $maxId = (string)$row['max_id'];
            if ($key === '' || $maxId === '') {
                continue;
            }
            if (!isset($maxByKey[$key]) || $this->compareCursorIds($maxId, $maxByKey[$key]) > 0) {
                $maxByKey[$key] = $maxId;
            }
        }

        $idKeys = array();
        foreach ($sessionKeys as $key) {
            if (preg_match('/^[0-9]+$/', (string)$key) === 1) {
                $idKeys[] = $key;
            }
        }
        if (count($idKeys) > 0) {
            $idPlaceholders = implode(',', array_fill(0, count($idKeys), '?'));
            $idQuery = 'SELECT CAST(`' . $primaryKey . '` AS CHAR) AS session_key, CAST(`' . $primaryKey . '` AS CHAR) AS max_id ' .
                'FROM `' . $this->table . '` WHERE (`linkedid` IS NULL OR `linkedid` = \'\') ' .
                'AND (`uniqueid` IS NULL OR `uniqueid` = \'\') AND `' . $primaryKey . '` IN (' . $idPlaceholders . ')' .
                $untilSql;
            $idValues = $idKeys;
            if ($untilId !== null) {
                $idValues[] = $untilId;
            }
            foreach ($this->fetchAssoc($f3, $idQuery, $idValues) as $row) {
                $key = trim((string)$row['session_key']);
                $maxId = (string)$row['max_id'];
                if ($key === '' || $maxId === '') {
                    continue;
                }
                if (!isset($maxByKey[$key]) || $this->compareCursorIds($maxId, $maxByKey[$key]) > 0) {
                    $maxByKey[$key] = $maxId;
                }
            }
        }

        return $maxByKey;
    }

    private function hasRowsAfter($f3, $schema, $afterId, $untilId)
    {
        $primaryKey = $schema['primary_key_column'];
        $query = 'SELECT 1 FROM `' . $this->table . '` WHERE `' . $primaryKey . '` > ?';
        $values = array($afterId);
        if ($untilId !== null) {
            $query .= ' AND `' . $primaryKey . '` <= ?';
            $values[] = $untilId;
        }
        $query .= ' LIMIT 1';
        $statement = $this->database($f3)->prepare($query);
        foreach ($values as $index => $value) {
            $statement->bindValue($index + 1, $value, \PDO::PARAM_STR);
        }
        $statement->execute();
        return $statement->fetchColumn() !== false;
    }

    private function aggregateSelectedSessions($f3, $schema, $sessionKeys, $untilId)
    {
        if (count($sessionKeys) === 0) {
            return array();
        }

        $memberRows = $this->fetchSessionMemberRows($f3, $schema, $sessionKeys, $untilId, false);
        $grouped = $this->groupRowsBySession($memberRows, $schema['primary_key_column']);
        $classes = $this->classifySessionRows($grouped);
        $incoming = array();
        $outgoing = array();
        $internal = array();
        $other = array();
        foreach ($sessionKeys as $key) {
            $kind = isset($classes[$key]) ? $classes[$key] : 'unresolved';
            if ($kind === 'incoming') {
                $incoming[] = $key;
            } elseif ($kind === 'outgoing') {
                $outgoing[] = $key;
            } elseif ($kind === 'internal') {
                $internal[] = $key;
            } else {
                $other[] = $key;
            }
        }

        $records = array();
        if (count($incoming) > 0) {
            $records = array_merge($records, $this->aggregateIncomingSessions($schema, $incoming, $grouped));
        }
        if (count($outgoing) > 0) {
            $records = array_merge($records, $this->aggregateOutgoingAttempts($f3, $schema, $outgoing, $grouped, $untilId));
        }
        if (count($internal) > 0) {
            $records = array_merge($records, $this->aggregateOtherSessions($schema, $internal, $grouped, 'internal'));
        }
        if (count($other) > 0) {
            $records = array_merge($records, $this->aggregateOtherSessions($schema, $other, $grouped, 'unresolved'));
        }

        usort($records, function ($a, $b) {
            $ai = isset($a['id']) ? $a['id'] : '0';
            $bi = isset($b['id']) ? $b['id'] : '0';
            if (strlen($ai) !== strlen($bi)) {
                return strlen($ai) < strlen($bi) ? -1 : 1;
            }
            if ($ai === $bi) {
                return 0;
            }
            return $ai < $bi ? -1 : 1;
        });
        return $records;
    }

    private function fetchSessionMemberRows($f3, $schema, $sessionKeys, $untilId, $identityOnly)
    {
        if (count($sessionKeys) === 0) {
            return array();
        }

        $primaryKey = $schema['primary_key_column'];
        $columns = $identityOnly
            ? 'CAST(`' . $primaryKey . '` AS CHAR) AS id, `linkedid`, `uniqueid`'
            : $this->sessionMemberSelectList($schema);
        $idKeys = array();
        foreach ($sessionKeys as $key) {
            if (preg_match('/^[0-9]+$/', (string)$key) === 1) {
                $idKeys[] = $key;
            }
        }

        $branches = array();
        $values = array();
        $placeholders = implode(',', array_fill(0, count($sessionKeys), '?'));
        $branches[] = 'SELECT ' . $columns . ' FROM `' . $this->table . '` WHERE `linkedid` IN (' . $placeholders . ')' .
            $this->untilIdSql($primaryKey, $untilId);
        foreach ($sessionKeys as $key) {
            $values[] = $key;
        }
        if ($untilId !== null) {
            $values[] = $untilId;
        }

        $branches[] = 'SELECT ' . $columns . ' FROM `' . $this->table . '` WHERE (`linkedid` IS NULL OR `linkedid` = \'\') ' .
            'AND `uniqueid` IN (' . $placeholders . ')' . $this->untilIdSql($primaryKey, $untilId);
        foreach ($sessionKeys as $key) {
            $values[] = $key;
        }
        if ($untilId !== null) {
            $values[] = $untilId;
        }

        if (count($idKeys) > 0) {
            $idPlaceholders = implode(',', array_fill(0, count($idKeys), '?'));
            $branches[] = 'SELECT ' . $columns . ' FROM `' . $this->table . '` WHERE (`linkedid` IS NULL OR `linkedid` = \'\') ' .
                'AND (`uniqueid` IS NULL OR `uniqueid` = \'\') AND `' . $primaryKey . '` IN (' . $idPlaceholders . ')' .
                $this->untilIdSql($primaryKey, $untilId);
            foreach ($idKeys as $key) {
                $values[] = $key;
            }
            if ($untilId !== null) {
                $values[] = $untilId;
            }
        }

        $rows = $this->fetchAssoc($f3, implode(' UNION ALL ', $branches), $values);
        $unique = array();
        foreach ($rows as $row) {
            $id = isset($row['id']) ? (string)$row['id'] : '';
            if ($id === '' || isset($unique[$id])) {
                continue;
            }
            $unique[$id] = $row;
        }
        return array_values($unique);
    }

    private function fetchUniqueidMemberRows($f3, $schema, $uniqueIds, $untilId)
    {
        if (count($uniqueIds) === 0) {
            return array();
        }
        $primaryKey = $schema['primary_key_column'];
        $placeholders = implode(',', array_fill(0, count($uniqueIds), '?'));
        $query = 'SELECT ' . $this->sessionMemberSelectList($schema) . ' FROM `' . $this->table . '` ' .
            'WHERE `uniqueid` IN (' . $placeholders . ')' . $this->untilIdSql($primaryKey, $untilId);
        $values = $uniqueIds;
        if ($untilId !== null) {
            $values[] = $untilId;
        }
        return $this->fetchAssoc($f3, $query, $values);
    }

    private function untilIdSql($primaryKey, $untilId)
    {
        if ($untilId === null) {
            return '';
        }
        return ' AND `' . $primaryKey . '` <= ?';
    }

    private function sessionMemberSelectList($schema)
    {
        $reporting = $this->reportingProjection($schema);
        $quoted = array();
        $seen = array();
        foreach ($reporting['columns'] as $column) {
            $quoted[] = 'CAST(`' . str_replace('`', '``', $column) . '` AS CHAR) AS `' . str_replace('`', '``', $column) . '`';
            $seen[strtolower($column)] = true;
        }
        if ($schema['primary_key_column'] !== null && !isset($seen[strtolower($schema['primary_key_column'])])) {
            $quoted[] = 'CAST(`' . $schema['primary_key_column'] . '` AS CHAR) AS id';
        } elseif ($schema['primary_key_column'] !== null && strtolower($schema['primary_key_column']) !== 'id') {
            $quoted[] = 'CAST(`' . $schema['primary_key_column'] . '` AS CHAR) AS id';
        }
        foreach (array('linkedid', 'uniqueid') as $required) {
            if (!isset($seen[$required]) && $this->schemaHasColumn($schema, $required)) {
                $quoted[] = '`' . $required . '`';
            }
        }
        return implode(', ', $quoted);
    }

    private function groupRowsBySession($rows, $primaryKey)
    {
        $grouped = array();
        foreach ($rows as $row) {
            $key = $this->sessionKeyFromIdentity($row, $primaryKey);
            if ($key === '') {
                continue;
            }
            if (!isset($grouped[$key])) {
                $grouped[$key] = array();
            }
            $grouped[$key][] = $row;
        }
        foreach ($grouped as $key => $sessionRows) {
            usort($sessionRows, array($this, 'compareSessionRows'));
            $grouped[$key] = $sessionRows;
        }
        return $grouped;
    }

    private function compareSessionRows($left, $right)
    {
        $leftId = isset($left['id']) ? $left['id'] : '0';
        $rightId = isset($right['id']) ? $right['id'] : '0';
        return $this->compareCursorIds($leftId, $rightId);
    }

    private function groupRowsByUniqueid($rows)
    {
        $grouped = array();
        foreach ($rows as $row) {
            $unique = isset($row['uniqueid']) ? trim((string)$row['uniqueid']) : '';
            if ($unique === '') {
                continue;
            }
            if (!isset($grouped[$unique])) {
                $grouped[$unique] = array();
            }
            $grouped[$unique][] = $row;
        }
        foreach ($grouped as $unique => $attemptRows) {
            usort($attemptRows, array($this, 'compareSessionRows'));
            $grouped[$unique] = $attemptRows;
        }
        return $grouped;
    }

    private function classifySessionRows($grouped)
    {
        $classes = array();
        foreach ($grouped as $key => $rows) {
            $nonAgentOrigin = 0;
            $inboundRouting = 0;
            $agentOrigin = 0;
            $agentDestination = 0;
            $nonAgentDestination = 0;
            foreach ($rows as $row) {
                $channel = isset($row['channel']) ? (string)$row['channel'] : '';
                $dstchannel = isset($row['dstchannel']) ? (string)$row['dstchannel'] : '';
                $lastapp = strtoupper(trim(isset($row['lastapp']) ? (string)$row['lastapp'] : ''));
                $dcontext = isset($row['dcontext']) ? (string)$row['dcontext'] : '';
                if ($channel !== '' && !$this->isAgentChannel($channel)) {
                    $nonAgentOrigin = 1;
                }
                if (in_array($lastapp, array('QUEUE', 'DIAL', 'FOLLOWME'), true) &&
                    (strpos($dcontext, 'ext-queues') === 0 || strpos($dcontext, 'ext-group') === 0 ||
                     strpos($dcontext, 'from-trunk') === 0 || strpos($dcontext, 'from-pstn') === 0 ||
                     strpos($dcontext, 'ivr-') === 0 || strpos($dcontext, 'ext-did') === 0)) {
                    $inboundRouting = 1;
                }
                if ($this->isAgentChannel($channel)) {
                    $agentOrigin = 1;
                }
                if ($this->isAgentChannel($dstchannel)) {
                    $agentDestination = 1;
                }
                if ($dstchannel !== '' && !$this->isAgentChannel($dstchannel)) {
                    $nonAgentDestination = 1;
                }
            }
            if ($nonAgentOrigin === 1 || $inboundRouting === 1) {
                $classes[$key] = 'incoming';
            } elseif ($agentOrigin === 1 && $nonAgentDestination === 1) {
                $classes[$key] = 'outgoing';
            } elseif ($agentOrigin === 1 && $agentDestination === 1) {
                $classes[$key] = 'internal';
            } elseif ($agentOrigin === 1) {
                $classes[$key] = 'outgoing';
            } else {
                $classes[$key] = 'unresolved';
            }
        }
        return $classes;
    }

    private function isAgentChannel($channel)
    {
        return preg_match('#' . self::AGENT_CHANNEL_REGEXP . '#', (string)$channel) === 1;
    }

    private function aggregateIncomingSessions($schema, $sessionKeys, $grouped)
    {
        $records = array();
        foreach ($sessionKeys as $key) {
            if (!isset($grouped[$key]) || count($grouped[$key]) === 0) {
                continue;
            }
            $rows = $grouped[$key];
            $records[] = $this->buildIncomingLogicalRecord(
                $this->scalarAggregateFromRows($schema, $rows, true, false),
                $this->anchorRowFromRows($rows, true),
                $this->agentEvidenceFromRows($schema, $rows)
            );
        }
        return $records;
    }

    private function aggregateOtherSessions($schema, $sessionKeys, $grouped, $kind)
    {
        $records = array();
        foreach ($sessionKeys as $key) {
            if (!isset($grouped[$key]) || count($grouped[$key]) === 0) {
                continue;
            }
            $rows = $grouped[$key];
            $records[] = $this->buildGenericLogicalRecord(
                $kind,
                $this->scalarAggregateFromRows($schema, $rows, true, false),
                $this->anchorRowFromRows($rows, false),
                $this->agentEvidenceFromRows($schema, $rows)
            );
        }
        return $records;
    }

    private function aggregateOutgoingAttempts($f3, $schema, $sessionKeys, $grouped, $untilId)
    {
        $uniqueIds = array();
        $seen = array();
        foreach ($sessionKeys as $key) {
            if (!isset($grouped[$key])) {
                continue;
            }
            foreach ($grouped[$key] as $row) {
                $unique = isset($row['uniqueid']) ? trim((string)$row['uniqueid']) : '';
                if ($unique === '' || isset($seen[$unique])) {
                    continue;
                }
                $seen[$unique] = true;
                $uniqueIds[] = $unique;
            }
        }
        if (count($uniqueIds) === 0) {
            return $this->aggregateOtherSessions($schema, $sessionKeys, $grouped, 'outgoing');
        }

        $attemptRows = $this->groupRowsByUniqueid(
            $this->fetchUniqueidMemberRows($f3, $schema, $uniqueIds, $untilId)
        );
        $records = array();
        foreach ($uniqueIds as $uniqueId) {
            if (!isset($attemptRows[$uniqueId]) || count($attemptRows[$uniqueId]) === 0) {
                continue;
            }
            $rows = $attemptRows[$uniqueId];
            $records[] = $this->buildOutgoingLogicalRecord(
                $this->scalarAggregateFromRows($schema, $rows, false, true),
                $this->anchorRowFromRows($rows, false)
            );
        }
        return $records;
    }

    private function scalarAggregateFromRows($schema, $rows, $incomingOutcome, $outgoingOutcome)
    {
        $minId = null;
        $maxId = null;
        $minCalldate = null;
        $minUnique = null;
        $maxLinked = null;
        $maxEnd = null;
        $billsec = 0;
        $agentAnswered = 0;
        $anyBusy = 0;
        $anyCongestion = 0;
        $anyFailed = 0;
        $anyNoAnswer = 0;
        $maxima = array(
            'recordingfile' => null,
            'did' => null,
            'accountcode' => null,
            'userfield' => null,
            'amaflags' => null,
            'sequence' => null,
            'peeraccount' => null,
            'cnum' => null,
            'cnam' => null,
            'clid' => null,
            'dst' => null
        );

        foreach ($rows as $row) {
            $id = isset($row['id']) ? (string)$row['id'] : '';
            if ($id !== '' && ($minId === null || $this->compareCursorIds($id, $minId) < 0)) {
                $minId = $id;
            }
            if ($id !== '' && ($maxId === null || $this->compareCursorIds($id, $maxId) > 0)) {
                $maxId = $id;
            }
            $calldate = isset($row['calldate']) ? (string)$row['calldate'] : '';
            if ($calldate !== '' && ($minCalldate === null || $calldate < $minCalldate)) {
                $minCalldate = $calldate;
            }
            $unique = isset($row['uniqueid']) ? (string)$row['uniqueid'] : '';
            if ($unique !== '' && ($minUnique === null || $unique < $minUnique)) {
                $minUnique = $unique;
            }
            $linked = isset($row['linkedid']) ? (string)$row['linkedid'] : '';
            if ($linked !== '' && ($maxLinked === null || $linked > $maxLinked)) {
                $maxLinked = $linked;
            }
            $duration = isset($row['duration']) ? (int)$row['duration'] : 0;
            $end = $this->calldatePlusSeconds($calldate, $duration);
            if ($end !== null && ($maxEnd === null || $end > $maxEnd)) {
                $maxEnd = $end;
            }
            $rowBillsec = isset($row['billsec']) ? (int)$row['billsec'] : 0;
            if ($rowBillsec > $billsec) {
                $billsec = $rowBillsec;
            }
            $disposition = strtoupper(trim(isset($row['disposition']) ? (string)$row['disposition'] : ''));
            $lastapp = strtoupper(trim(isset($row['lastapp']) ? (string)$row['lastapp'] : ''));
            $dstchannel = isset($row['dstchannel']) ? (string)$row['dstchannel'] : '';
            if ($incomingOutcome) {
                if ($disposition === 'ANSWERED' && $lastapp !== 'QUEUE' && $this->isAgentChannel($dstchannel)) {
                    $agentAnswered = 1;
                }
            } elseif ($disposition === 'ANSWERED') {
                $agentAnswered = 1;
            }
            if ($disposition === 'BUSY') {
                $anyBusy = 1;
            }
            if ($disposition === 'CONGESTION') {
                $anyCongestion = 1;
            }
            if ($disposition === 'FAILED') {
                $anyFailed = 1;
            }
            if ($disposition === 'NO ANSWER') {
                $anyNoAnswer = 1;
            }
            foreach ($maxima as $column => $current) {
                if (!$this->schemaHasColumn($schema, $column) || !isset($row[$column])) {
                    continue;
                }
                $value = (string)$row[$column];
                if ($column === 'recordingfile' && $value === '') {
                    continue;
                }
                if ($current === null || $value > $current) {
                    $maxima[$column] = $value;
                }
            }
        }

        $duration = 0;
        if ($minCalldate !== null && $maxEnd !== null) {
            $startTs = strtotime($minCalldate);
            if ($startTs !== false) {
                $duration = $maxEnd - $startTs;
                if ($duration < 0) {
                    $duration = 0;
                }
            }
        }

        $aggregate = array(
            'id' => $minId === null ? '0' : $minId,
            'max_source_id' => $maxId === null ? '0' : $maxId,
            'calldate' => $minCalldate === null ? '' : $minCalldate,
            'uniqueid' => $minUnique === null ? '' : $minUnique,
            'linkedid' => $maxLinked === null ? '' : $maxLinked,
            'source_row_count' => count($rows),
            'duration' => (string)$duration,
            'billsec' => (string)$billsec,
            'agent_answered' => $agentAnswered,
            'any_busy' => $anyBusy,
            'any_congestion' => $anyCongestion,
            'any_failed' => $anyFailed,
            'any_noanswer' => $outgoingOutcome ? $anyNoAnswer : 0,
            'recordingfile' => $maxima['recordingfile'],
            'did' => $maxima['did'],
            'accountcode' => $maxima['accountcode'],
            'userfield' => $maxima['userfield'],
            'amaflags' => $maxima['amaflags'] === null ? '0' : $maxima['amaflags'],
            'sequence' => $maxima['sequence'] === null ? '0' : $maxima['sequence'],
            'peeraccount' => $maxima['peeraccount'],
            'cnum' => $maxima['cnum'],
            'cnam' => $maxima['cnam'],
            'clid' => $maxima['clid'],
            'dst' => $maxima['dst']
        );
        return $aggregate;
    }

    private function calldatePlusSeconds($calldate, $seconds)
    {
        $start = strtotime((string)$calldate);
        if ($start === false) {
            return null;
        }
        return $start + (int)$seconds;
    }

    private function anchorRowFromRows($rows, $preferNonAgent)
    {
        if ($preferNonAgent) {
            foreach ($rows as $row) {
                $channel = isset($row['channel']) ? (string)$row['channel'] : '';
                if ($channel === '' || !$this->isAgentChannel($channel)) {
                    return $row;
                }
            }
        }
        return $rows[0];
    }

    private function agentEvidenceFromRows($schema, $rows)
    {
        $byExtension = array();
        foreach ($rows as $row) {
            $dstchannel = isset($row['dstchannel']) ? (string)$row['dstchannel'] : '';
            if (!$this->isAgentChannel($dstchannel)) {
                continue;
            }
            $parts = explode('/', $dstchannel);
            $tail = $parts[count($parts) - 1];
            $extension = $tail;
            $dash = strpos($tail, '-');
            if ($dash !== false) {
                $extension = substr($tail, 0, $dash);
            }
            if ($extension === '') {
                continue;
            }
            if (!isset($byExtension[$extension])) {
                $byExtension[$extension] = array(
                    'id' => isset($row['id']) ? (string)$row['id'] : '',
                    'uniqueid' => isset($row['uniqueid']) ? (string)$row['uniqueid'] : '',
                    'calldate' => isset($row['calldate']) ? (string)$row['calldate'] : '',
                    'duration' => 0,
                    'billsec' => 0,
                    'answered' => 0,
                    'rang' => 0,
                    'dstchannel' => $dstchannel,
                    'sequence' => $this->schemaHasColumn($schema, 'sequence') && isset($row['sequence']) ? (string)$row['sequence'] : '',
                    'recordingfile' => ''
                );
            }
            $evidence = $byExtension[$extension];
            $duration = isset($row['duration']) ? (int)$row['duration'] : 0;
            if ($duration > $evidence['duration']) {
                $evidence['duration'] = $duration;
            }
            $billsec = isset($row['billsec']) ? (int)$row['billsec'] : 0;
            if ($billsec > $evidence['billsec']) {
                $evidence['billsec'] = $billsec;
            }
            $disposition = strtoupper(trim(isset($row['disposition']) ? (string)$row['disposition'] : ''));
            $lastapp = strtoupper(trim(isset($row['lastapp']) ? (string)$row['lastapp'] : ''));
            if ($disposition === 'ANSWERED' && $lastapp !== 'QUEUE') {
                $evidence['answered'] = 1;
            }
            if ($disposition === 'ANSWERED' || $disposition === 'NO ANSWER' || $duration > 0) {
                $evidence['rang'] = 1;
            }
            if ($this->schemaHasColumn($schema, 'sequence') && isset($row['sequence'])) {
                $sequence = (string)$row['sequence'];
                if ($evidence['sequence'] === '' || $sequence > $evidence['sequence']) {
                    $evidence['sequence'] = $sequence;
                }
            }
            if ($this->schemaHasColumn($schema, 'recordingfile') && isset($row['recordingfile'])) {
                $recording = (string)$row['recordingfile'];
                if ($recording !== '' && ($evidence['recordingfile'] === '' || $recording > $evidence['recordingfile'])) {
                    $evidence['recordingfile'] = $recording;
                }
            }
            $unique = isset($row['uniqueid']) ? (string)$row['uniqueid'] : '';
            if ($unique !== '' && ($evidence['uniqueid'] === '' || $unique < $evidence['uniqueid'])) {
                $evidence['uniqueid'] = $unique;
            }
            $calldate = isset($row['calldate']) ? (string)$row['calldate'] : '';
            if ($calldate !== '' && ($evidence['calldate'] === '' || $calldate < $evidence['calldate'])) {
                $evidence['calldate'] = $calldate;
            }
            $byExtension[$extension] = $evidence;
        }

        $agents = array();
        foreach ($byExtension as $extension => $evidence) {
            $answered = ((int)$evidence['answered'] === 1);
            $rang = ((int)$evidence['rang'] === 1) || $answered;
            if (!$rang && !$answered) {
                continue;
            }
            $agents[] = array(
                'id' => (string)$evidence['id'],
                'uniqueid' => (string)$evidence['uniqueid'],
                'calldate' => (string)$evidence['calldate'],
                'duration' => (string)$evidence['duration'],
                'billsec' => $answered ? (string)$evidence['billsec'] : '0',
                'disposition' => $answered ? 'ANSWERED' : 'NO ANSWER',
                'dstchannel' => (string)$evidence['dstchannel'],
                'extension' => (string)$extension,
                'sequence' => (string)$evidence['sequence'],
                'recordingfile' => (string)$evidence['recordingfile'],
                'rang' => true,
                'answered' => $answered
            );
        }
        return $agents;
    }

    private function buildIncomingLogicalRecord($aggregate, $anchor, $agents)
    {
        $answered = ((int)$aggregate['agent_answered'] === 1);
        $disposition = $answered ? 'ANSWERED' : 'NO ANSWER';
        $billsec = $answered ? (string)$aggregate['billsec'] : '0';
        $recording = $aggregate['recordingfile'] === null ? '' : (string)$aggregate['recordingfile'];
        foreach ($agents as $agent) {
            if ($recording === '' && $agent['recordingfile'] !== '') {
                $recording = $agent['recordingfile'];
            }
        }
        $record = $this->logicalRecordFromAnchor($anchor, $aggregate, 'incoming', $disposition, $billsec, $recording);
        // Agent destinations live in logical_call_evidence so reports count one answered call
        // or one miss per distinct ringing extension, not the inbound technical leg.
        $record['dstchannel'] = '';
        $record['logical_call_evidence'] = array(
            'kind' => 'incoming',
            'source_row_count' => (int)$aggregate['source_row_count'],
            'max_source_id' => (string)$aggregate['max_source_id'],
            'agents' => $agents
        );
        return $record;
    }

    private function buildOutgoingLogicalRecord($aggregate, $anchor)
    {
        $disposition = 'FAILED';
        if ((int)$aggregate['agent_answered'] === 1) {
            $disposition = 'ANSWERED';
        } elseif ((int)$aggregate['any_busy'] === 1) {
            $disposition = 'BUSY';
        } elseif ((int)$aggregate['any_congestion'] === 1) {
            $disposition = 'CONGESTION';
        } elseif (isset($aggregate['any_noanswer']) && (int)$aggregate['any_noanswer'] === 1) {
            $disposition = 'NO ANSWER';
        } elseif ((int)$aggregate['any_failed'] === 1) {
            $disposition = 'FAILED';
        } else {
            $disposition = strtoupper(trim((string)$anchor['disposition']));
            if ($disposition === '') {
                $disposition = 'FAILED';
            }
        }
        $billsec = $disposition === 'ANSWERED' ? (string)$aggregate['billsec'] : '0';
        $recording = $aggregate['recordingfile'] === null ? '' : (string)$aggregate['recordingfile'];
        $record = $this->logicalRecordFromAnchor($anchor, $aggregate, 'outgoing', $disposition, $billsec, $recording);
        if (isset($aggregate['dst']) && trim((string)$aggregate['dst']) !== '') {
            $record['dst'] = (string)$aggregate['dst'];
        }
        $record['logical_call_evidence'] = array(
            'kind' => 'outgoing',
            'source_row_count' => (int)$aggregate['source_row_count'],
            'max_source_id' => (string)$aggregate['max_source_id'],
            'agents' => array()
        );
        return $record;
    }

    private function buildGenericLogicalRecord($kind, $aggregate, $anchor, $agents)
    {
        $answered = ((int)$aggregate['agent_answered'] === 1);
        $disposition = $answered ? 'ANSWERED' : strtoupper(trim((string)$anchor['disposition']));
        if ($disposition === '') {
            $disposition = 'NO ANSWER';
        }
        $billsec = $answered ? (string)$aggregate['billsec'] : '0';
        $recording = $aggregate['recordingfile'] === null ? '' : (string)$aggregate['recordingfile'];
        $record = $this->logicalRecordFromAnchor($anchor, $aggregate, $kind, $disposition, $billsec, $recording);
        $record['logical_call_evidence'] = array(
            'kind' => $kind,
            'source_row_count' => (int)$aggregate['source_row_count'],
            'max_source_id' => (string)$aggregate['max_source_id'],
            'agents' => $agents
        );
        return $record;
    }

    private function logicalRecordFromAnchor($anchor, $aggregate, $kind, $disposition, $billsec, $recording)
    {
        $duration = (string)$aggregate['duration'];
        $record = array(
            'id' => (string)$aggregate['id'],
            'calldate' => (string)$aggregate['calldate'],
            'clid' => $this->firstNonEmpty($aggregate['clid'], isset($anchor['clid']) ? $anchor['clid'] : ''),
            'src' => isset($anchor['src']) ? (string)$anchor['src'] : '',
            'dst' => isset($anchor['dst']) ? (string)$anchor['dst'] : '',
            'dcontext' => isset($anchor['dcontext']) ? (string)$anchor['dcontext'] : '',
            'channel' => isset($anchor['channel']) ? (string)$anchor['channel'] : '',
            'dstchannel' => isset($anchor['dstchannel']) ? (string)$anchor['dstchannel'] : '',
            'lastapp' => isset($anchor['lastapp']) ? (string)$anchor['lastapp'] : '',
            'lastdata' => isset($anchor['lastdata']) ? (string)$anchor['lastdata'] : '',
            'duration' => $duration,
            'billsec' => $billsec,
            'disposition' => $disposition,
            'amaflags' => (string)$aggregate['amaflags'],
            'accountcode' => $aggregate['accountcode'] === null ? '' : (string)$aggregate['accountcode'],
            'uniqueid' => (string)$aggregate['uniqueid'],
            'linkedid' => (string)$aggregate['linkedid'],
            'sequence' => (string)$aggregate['sequence'],
            'peeraccount' => $aggregate['peeraccount'] === null ? '' : (string)$aggregate['peeraccount'],
            'userfield' => $aggregate['userfield'] === null ? '' : (string)$aggregate['userfield'],
            'did' => $this->firstNonEmpty($aggregate['did'], isset($anchor['did']) ? $anchor['did'] : ''),
            'recordingfile' => $recording,
            'cnum' => $this->firstNonEmpty($aggregate['cnum'], isset($anchor['cnum']) ? $anchor['cnum'] : ''),
            'cnam' => $this->firstNonEmpty($aggregate['cnam'], isset($anchor['cnam']) ? $anchor['cnam'] : ''),
            'logical_call_kind' => $kind,
            'source_row_count' => (string)$aggregate['source_row_count']
        );
        return $record;
    }

    private function reportingSelectColumns($schema)
    {
        $reporting = $this->reportingProjection($schema);
        $quoted = array();
        foreach ($reporting['columns'] as $column) {
            $quoted[] = 'c.`' . str_replace('`', '``', $column) . '`';
        }
        return implode(', ', $quoted);
    }

    private function sessionKeySqlPrefixed($alias, $primaryKey)
    {
        return 'IF(' . $alias . '.`linkedid` IS NULL OR ' . $alias . '.`linkedid` = \'\', ' .
            'IF(' . $alias . '.`uniqueid` IS NULL OR ' . $alias . '.`uniqueid` = \'\', CAST(' . $alias . '.`' . $primaryKey . '` AS CHAR), ' . $alias . '.`uniqueid`), ' .
            $alias . '.`linkedid`)';
    }

    private function fetchAssoc($f3, $query, $values)
    {
        $statement = $this->database($f3)->prepare($query);
        foreach ($values as $index => $value) {
            $statement->bindValue($index + 1, $value, \PDO::PARAM_STR);
        }
        $statement->execute();
        return $statement->fetchAll(\PDO::FETCH_ASSOC);
    }

    private function firstNonEmpty($primary, $fallback)
    {
        $primary = $primary === null ? '' : trim((string)$primary);
        if ($primary !== '') {
            return $primary;
        }
        return $fallback === null ? '' : trim((string)$fallback);
    }

    private function schemaHasColumn($schema, $column)
    {
        foreach ($schema['columns'] as $available) {
            if (strtolower($available) === strtolower($column)) {
                return true;
            }
        }
        return false;
    }

    private function optionalMaxSql($schema, $column, $nullIfEmpty)
    {
        if (!$this->schemaHasColumn($schema, $column)) {
            return 'NULL';
        }
        if ($nullIfEmpty) {
            return 'MAX(NULLIF(`' . $column . '`, \'\'))';
        }
        return 'MAX(`' . $column . '`)';
    }

    /**
     * Returns null when ring-attempt collapse can prove redundancy on this table, otherwise the
     * reason it cannot (records are then returned uncollapsed).
     */
    private function ringAttemptCollapseUnavailable($schema, $projection)
    {
        if ($schema['primary_key_column'] === null) {
            return 'no_primary_key';
        }
        $available = array();
        foreach ($schema['columns'] as $column) {
            $available[strtolower($column)] = true;
        }
        $missing = array();
        foreach (self::$ringAttemptColumns as $column) {
            if (!isset($available[$column])) {
                $missing[] = $column;
            }
        }
        if (count($missing) > 0) {
            return 'missing_columns:' . implode(',', $missing);
        }
        return null;
    }

    /**
     * Folds provably redundant unanswered incoming agent-ring rows of one page into the first
     * row of their group. Every folded row stays identifiable (id) and keeps the only values
     * that differ (calldate, duration, dstchannel, sequence), so the full raw evidence can be
     * reconstructed. Works only on the already bounded page; no grouping query touches the PBX.
     */
    private function collapseRingAttempts($records, $primaryKey)
    {
        $out = array();
        $groupIndex = array();
        $groupStart = array();
        $collapsed = 0;
        foreach ($records as $record) {
            $key = $this->ringAttemptFoldKey($record, $primaryKey);
            if ($key === null) {
                $out[] = $record;
                continue;
            }
            $startedAt = strtotime((string)$record['calldate']);
            if (isset($groupIndex[$key]) &&
                abs($startedAt - $groupStart[$key]) <= self::RING_ATTEMPT_FOLD_WINDOW_SECONDS) {
                $index = $groupIndex[$key];
                if (!isset($out[$index]['collapsed_ring_attempts'])) {
                    $out[$index]['collapsed_ring_attempts'] = array();
                }
                $out[$index]['collapsed_ring_attempts'][] = $this->ringAttemptEvidence($record, $primaryKey);
                $out[$index]['collapsed_count'] = count($out[$index]['collapsed_ring_attempts']);
                $collapsed++;
                continue;
            }
            $groupIndex[$key] = count($out);
            $groupStart[$key] = $startedAt;
            $out[] = $record;
        }
        return array('records' => $out, 'collapsed_count' => $collapsed);
    }

    /**
     * Returns the fold group of an unanswered agent-ring row, or null when the row must be
     * returned as is. Only rows whose every attribution-relevant column is identical to their
     * representative fold together: same call (linkedid), same originating channel (uniqueid,
     * channel), same routing step (dst, lastapp, lastdata, contexts) and same agent device.
     * Answered legs, recorded legs, trunk or Local destinations, agent-originated (outgoing or
     * internal) legs, transfers and rows lacking call identity are never folded.
     */
    private function ringAttemptFoldKey($record, $primaryKey)
    {
        foreach (self::$ringAttemptColumns as $column) {
            if (!array_key_exists($column, $record) || $record[$column] === null) {
                return null;
            }
        }
        if (strtoupper(trim((string)$record['disposition'])) !== 'NO ANSWER') {
            return null;
        }
        $billsec = trim((string)$record['billsec']);
        if ($billsec !== '0') {
            return null;
        }
        if (isset($record['recordingfile']) && trim((string)$record['recordingfile']) !== '') {
            return null;
        }
        if (trim((string)$record['linkedid']) === '' || trim((string)$record['uniqueid']) === '') {
            return null;
        }
        $app = strtolower(trim((string)$record['lastapp']));
        if ($app !== 'dial' && $app !== 'queue') {
            return null;
        }
        if (preg_match('/^(SIP|PJSIP|IAX2)\/([0-9]{2,6})-[0-9a-f]+$/i', trim((string)$record['dstchannel']), $agent) !== 1) {
            return null;
        }
        $channel = trim((string)$record['channel']);
        if ($channel === '' || preg_match('/^(SIP|PJSIP|IAX2)\/[0-9]{2,6}-[0-9a-f]+$/i', $channel) === 1) {
            return null;
        }
        if (strtotime((string)$record['calldate']) === false) {
            return null;
        }

        $fields = $record;
        unset($fields[$primaryKey]);
        foreach (self::$ringAttemptVaryingColumns as $column) {
            unset($fields[$column]);
        }
        ksort($fields);
        $fields['__agent_device'] = strtoupper($agent[1]) . '/' . $agent[2];
        $encoded = json_encode($fields, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
        if ($encoded === false) {
            return null;
        }
        return sha1($encoded);
    }

    private function ringAttemptEvidence($record, $primaryKey)
    {
        $evidence = array('id' => (string)$record[$primaryKey]);
        foreach (self::$ringAttemptVaryingColumns as $column) {
            if (array_key_exists($column, $record)) {
                $evidence[$column] = $record[$column] === null ? null : (string)$record[$column];
            }
        }
        return $evidence;
    }

    private function methodNotAllowed()
    {
        $this->respondError(405, 'method_not_allowed', 'CDR resources are read-only.');
    }

    private function databaseError(\PDOException $e)
    {
        if ($e->getCode() === '42S22' || $e->getCode() === '42S02') {
            self::invalidateSchemaCache();
        }
        error_log('CDR database request failed (SQLSTATE ' . $e->getCode() . ').');
        $this->respondError(503, 'database_unavailable', 'Unable to retrieve CDR data.');
    }

    private function respondSuccess($data)
    {
        $this->respond(200, array('success' => true, 'data' => $data));
    }

    private function respondError($status, $code, $message, $data = null)
    {
        $response = array(
            'success' => false,
            'error' => array('code' => $code, 'message' => $message)
        );
        if ($data !== null) {
            $response['data'] = $data;
        }

        $this->respond($status, $response);
    }

    private function respond($status, $response)
    {
        http_response_code($status);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode($response, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
        die();
    }
}
