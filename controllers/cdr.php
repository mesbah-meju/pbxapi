<?php

class cdr
{
    private $pdo;

    private $database = 'asteriskcdrdb';
    private $table = 'cdr';

    public function __construct($f3)
    {
        security::applyCors($f3);
        header('Cache-Control: no-store');

        $auth = new authorize();
        $auth->authorized($f3);

        set_time_limit(10);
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

            $query = 'SELECT * FROM `' . $this->table . '` WHERE `' .
                $schema['primary_key_column'] . '` > ?';
            $values = array($afterId);

            if ($f3->exists('GET.until_id')) {
                $untilId = $this->cursorParameter(
                    $f3->get('GET.until_id'),
                    true,
                    'until_id',
                    $schema
                );
                $query .= ' AND `' . $schema['primary_key_column'] . '` <= ?';
                $values[] = $untilId;
            }

            $query .= ' ORDER BY `' . $schema['primary_key_column'] . '` ASC LIMIT ?';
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

            $primaryKey = $schema['primary_key_column'];
            foreach ($records as &$record) {
                $record[$primaryKey] = (string)$record[$primaryKey];
            }
            unset($record);

            $nextCursor = $afterId;
            if (count($records) > 0) {
                $nextCursor = (string)$records[count($records) - 1][$primaryKey];
            }

            $this->respondSuccess(array(
                'records' => $records,
                'count' => count($records),
                'next_cursor' => $nextCursor,
                'has_more' => $hasMore
            ));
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

            $this->respondSuccess($publicSchema);
        } catch (\PDOException $e) {
            $this->databaseError($e);
        }
    }

    public function get($f3, $params = array())
    {
        $this->respondError(
            404,
            'not_found',
            'Use /cdr/records, /cdr/latest, /cdr/schema, or authenticated /cdr/db-repair/status.'
        );
    }

    public function post($f3, $params = array())
    {
        // Schema repair is routed to cdrrepair (/cdr/db-repair), not generic CDR POST.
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

    private function inspectSchema($f3)
    {
        $statement = $this->database($f3)->prepare(
            'SELECT COLUMN_NAME, COLUMN_TYPE, COLUMN_KEY ' .
            'FROM information_schema.COLUMNS ' .
            'WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? ' .
            'ORDER BY ORDINAL_POSITION'
        );
        $statement->execute(array($this->database, $this->table));
        $columns = $statement->fetchAll(\PDO::FETCH_ASSOC);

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

        return array(
            'columns' => array_column($columns, 'COLUMN_NAME'),
            'primary_key_columns' => array_column($primaryKeys, 'COLUMN_NAME'),
            'primary_key_column' => $primaryKey === null ? null : $primaryKey['COLUMN_NAME'],
            'primary_key_type' => $type,
            'numeric_keyset_pagination_supported' => $supported,
            'maximum_cursor' => $supported ? $this->maximumCursor($type) : null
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
                $schema['numeric_keyset_pagination_supported']
        );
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
            return 500;
        }

        if (!is_string($value) || preg_match('/^[0-9]{1,4}$/D', $value) !== 1) {
            $this->respondError(400, 'invalid_parameter', 'limit must be an integer between 1 and 1000.');
        }

        $limit = (int)$value;
        if ($limit < 1 || $limit > 1000) {
            $this->respondError(400, 'invalid_parameter', 'limit must be an integer between 1 and 1000.');
        }

        return $limit;
    }

    private function methodNotAllowed()
    {
        $this->respondError(405, 'method_not_allowed', 'CDR resources are read-only.');
    }

    private function databaseError(\PDOException $e)
    {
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
