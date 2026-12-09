<?php

/**
 * Authenticated CDR schema repair for Automas API.
 * JSON only — no public HTML. Does not run during ordinary CDR reads.
 */
class cdrrepair
{
    private $database = 'asteriskcdrdb';
    private $table = 'cdr';

    public function __construct($f3)
    {
        security::applyCors($f3);
        header('Cache-Control: no-store');
        header('Content-Type: application/json;charset=utf-8');

        $auth = new authorize();
        $auth->authorized($f3);
        security::requirePermission($f3, security::PERM_ADMIN);

        set_time_limit(120);
    }

    /**
     * GET /cdr/db-repair/status
     */
    public function status($f3)
    {
        try {
            $assessment = $this->assessSchema($this->readDb($f3));
            security::logEvent('cdr_repair_status', array(
                'user' => (string)$f3->get('AUTH_USER'),
                'state' => $assessment['state'],
                'repairable' => $assessment['repairable'] ? '1' : '0'
            ));
            $this->respondSuccess(array(
                'operation' => 'cdr_db_repair_status',
                'assessment' => $assessment,
                'repair_endpoint' => '/cdr/db-repair',
                'approval_required' => true,
                'notes' => array(
                    'Ordinary CDR retrieval never alters schema.',
                    'Repair requires confirm_backup_completed, confirm_maintenance_window, and approval_token.',
                    'ALTER is executed only with the maintenance database account.'
                )
            ));
        } catch (\PDOException $e) {
            $this->failDatabase($e, 'status');
        } catch (Exception $e) {
            $this->failGeneric($e, 'status');
        }
    }

    /**
     * POST /cdr/db-repair
     */
    public function repair($f3)
    {
        $lock = null;
        try {
            $input = $this->parseJsonBody($f3);
            $this->assertRepairApproval($f3, $input);

            $lock = $this->acquireLock($f3);
            $readDb = $this->readDb($f3);
            $before = $this->assessSchema($readDb);

            if ($before['state'] === 'compatible') {
                security::logEvent('cdr_repair_noop', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'already_compatible'
                ));
                $this->respondSuccess(array(
                    'operation' => 'cdr_db_repair',
                    'result' => 'already_compatible',
                    'changed' => false,
                    'assessment' => $before
                ));
            }

            if (!$before['repairable']) {
                security::logEvent('cdr_repair_blocked', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'state' => $before['state'],
                    'reason' => $before['detail_code']
                ));
                $this->respondError(
                    409,
                    $before['detail_code'],
                    $before['message'],
                    array('assessment' => $before, 'changed' => false)
                );
            }

            $maintDb = $this->maintDb($f3);
            // Re-check under maintenance connection before ALTER (idempotent / race-safe).
            $recheck = $this->assessSchema($maintDb);
            if ($recheck['state'] === 'compatible') {
                security::logEvent('cdr_repair_noop', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'became_compatible_before_alter'
                ));
                $this->respondSuccess(array(
                    'operation' => 'cdr_db_repair',
                    'result' => 'already_compatible',
                    'changed' => false,
                    'assessment' => $recheck
                ));
            }
            if (!$recheck['repairable']) {
                $this->respondError(
                    409,
                    $recheck['detail_code'],
                    $recheck['message'],
                    array('assessment' => $recheck, 'changed' => false)
                );
            }

            // Additive only: new AUTO_INCREMENT PK column. Existing rows preserved.
            $maintDb->exec(
                'ALTER TABLE `' . $this->table . '` ' .
                'ADD COLUMN `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY FIRST'
            );

            $after = $this->assessSchema($maintDb);
            if ($after['state'] !== 'compatible') {
                security::logEvent('cdr_repair_failed', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'post_alter_incompatible'
                ));
                $this->respondError(
                    500,
                    'repair_verification_failed',
                    'Repair ran but the resulting primary key is not compatible with CDR sync.',
                    array('assessment' => $after, 'changed' => true)
                );
            }

            security::logEvent('cdr_repair_completed', array(
                'user' => (string)$f3->get('AUTH_USER'),
                'primary_key_column' => $after['primary_key_column'],
                'primary_key_type' => $after['primary_key_type']
            ));

            $this->respondSuccess(array(
                'operation' => 'cdr_db_repair',
                'result' => 'repaired',
                'changed' => true,
                'records_preserved' => true,
                'assessment_before' => $before,
                'assessment' => $after
            ));
        } catch (\PDOException $e) {
            $this->failDatabase($e, 'repair');
        } catch (Exception $e) {
            $this->failGeneric($e, 'repair');
        } finally {
            $this->releaseLock($lock);
        }
    }

    private function assertRepairApproval($f3, $input)
    {
        $backup = !empty($input['confirm_backup_completed']) &&
            ($input['confirm_backup_completed'] === true
                || $input['confirm_backup_completed'] === 1
                || $input['confirm_backup_completed'] === '1'
                || $input['confirm_backup_completed'] === 'true');
        $maint = !empty($input['confirm_maintenance_window']) &&
            ($input['confirm_maintenance_window'] === true
                || $input['confirm_maintenance_window'] === 1
                || $input['confirm_maintenance_window'] === '1'
                || $input['confirm_maintenance_window'] === 'true');
        $token = isset($input['approval_token']) ? (string)$input['approval_token'] : '';
        $expected = (string)$f3->get('CDR_REPAIR_APPROVAL_TOKEN');

        if ($expected === '') {
            security::logEvent('cdr_repair_blocked', array('reason' => 'approval_token_not_configured'));
            $this->respondError(
                503,
                'repair_not_configured',
                'CDR repair approval token is not configured on the server.'
            );
        }
        if (!$backup || !$maint || $token === '' || !hash_equals($expected, $token)) {
            security::logEvent('cdr_repair_blocked', array(
                'reason' => 'approval_rejected',
                'backup_confirmed' => $backup ? '1' : '0',
                'maintenance_confirmed' => $maint ? '1' : '0'
            ));
            $this->respondError(
                403,
                'repair_approval_required',
                'Explicit backup confirmation, maintenance confirmation, and a valid approval_token are required.'
            );
        }
    }

    private function parseJsonBody($f3)
    {
        $body = $f3->get('BODY');
        if (!is_string($body) || trim($body) === '') {
            // Also accept form fields for non-JSON clients.
            return array(
                'confirm_backup_completed' => $f3->get('POST.confirm_backup_completed'),
                'confirm_maintenance_window' => $f3->get('POST.confirm_maintenance_window'),
                'approval_token' => $f3->get('POST.approval_token')
            );
        }
        $input = json_decode($body, true);
        if (!is_array($input)) {
            $this->respondError(400, 'invalid_json', 'Request body must be a JSON object.');
        }
        return $input;
    }

    /**
     * Assess whether CDR PK is compatible with cursor sync (same rules as cdr.php).
     */
    private function assessSchema(\PDO $db)
    {
        $schemaName = $this->database;
        // Prefer configured CDR DB name when available.
        $f3 = \Base::instance();
        if ($f3->exists('CDR_DB_NAME') && $f3->get('CDR_DB_NAME') !== '') {
            $schemaName = $f3->get('CDR_DB_NAME');
        }

        $statement = $db->prepare(
            'SELECT COLUMN_NAME, COLUMN_TYPE, COLUMN_KEY, EXTRA ' .
            'FROM information_schema.COLUMNS ' .
            'WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? ' .
            'ORDER BY ORDINAL_POSITION'
        );
        $statement->execute(array($schemaName, $this->table));
        $columns = $statement->fetchAll(\PDO::FETCH_ASSOC);
        if (!is_array($columns) || count($columns) === 0) {
            return array(
                'state' => 'unavailable',
                'repairable' => false,
                'detail_code' => 'cdr_table_missing',
                'message' => 'CDR table was not found.',
                'database_name' => $schemaName,
                'table_name' => $this->table,
                'primary_key_columns' => array(),
                'primary_key_column' => null,
                'primary_key_type' => null,
                'id_column_present' => false,
                'numeric_keyset_pagination_supported' => false
            );
        }

        $primaryKeys = array();
        $idColumn = null;
        foreach ($columns as $column) {
            if ($column['COLUMN_KEY'] === 'PRI') {
                $primaryKeys[] = $column;
            }
            if (strtolower($column['COLUMN_NAME']) === 'id') {
                $idColumn = $column;
            }
        }

        $primaryKey = count($primaryKeys) === 1 ? $primaryKeys[0] : null;
        $type = $primaryKey === null ? null : $primaryKey['COLUMN_TYPE'];
        $supported = $type !== null && preg_match(
            '/^(tinyint|smallint|mediumint|int|integer|bigint)(?:\(\d+\))?(?: unsigned)?$/i',
            $type
        ) === 1;

        $base = array(
            'database_name' => $schemaName,
            'table_name' => $this->table,
            'available_columns' => array_column($columns, 'COLUMN_NAME'),
            'primary_key_columns' => array_column($primaryKeys, 'COLUMN_NAME'),
            'primary_key_column' => $primaryKey === null ? null : $primaryKey['COLUMN_NAME'],
            'primary_key_type' => $type,
            'id_column_present' => $idColumn !== null,
            'numeric_keyset_pagination_supported' => $supported
        );

        if ($supported) {
            return array_merge($base, array(
                'state' => 'compatible',
                'repairable' => false,
                'detail_code' => 'already_compatible',
                'message' => 'CDR primary key is compatible with cursor synchronization.'
            ));
        }

        if (count($primaryKeys) > 0) {
            return array_merge($base, array(
                'state' => 'manual_review_required',
                'repairable' => false,
                'detail_code' => 'incompatible_primary_key',
                'message' => 'An existing primary key is not compatible with CDR sync. Manual DBA review is required; automatic repair will not alter it.'
            ));
        }

        if ($idColumn !== null) {
            return array_merge($base, array(
                'state' => 'manual_review_required',
                'repairable' => false,
                'detail_code' => 'id_column_exists_without_compatible_pk',
                'message' => 'An id column exists without a compatible primary key. Manual review is required to avoid data loss or duplicate-key failures.'
            ));
        }

        return array_merge($base, array(
            'state' => 'needs_repair',
            'repairable' => true,
            'detail_code' => 'missing_primary_key',
            'message' => 'CDR table has no primary key and no id column. Additive AUTO_INCREMENT id primary key repair is available after explicit approval.'
        ));
    }

    private function readDb($f3)
    {
        $factory = $f3->get('CDR_DB_FACTORY');
        if (!is_callable($factory)) {
            $this->respondError(503, 'database_unavailable', 'CDR database connection is unavailable.');
        }
        return $factory();
    }

    private function maintDb($f3)
    {
        $factory = $f3->get('CDR_MAINT_DB_FACTORY');
        if (!is_callable($factory)) {
            security::logEvent('cdr_repair_blocked', array('reason' => 'maint_db_not_configured'));
            $this->respondError(
                503,
                'maintenance_database_unavailable',
                'CDR maintenance database credentials are not configured.'
            );
        }
        try {
            return $factory();
        } catch (\PDOException $e) {
            $this->failDatabase($e, 'maint_connect');
        }
    }

    private function acquireLock($f3)
    {
        $runtime = $f3->exists('AUTOMASAPI_RUNTIME')
            ? $f3->get('AUTOMASAPI_RUNTIME')
            : '/var/lib/automasapi';
        if (!is_dir($runtime)) {
            @mkdir($runtime, 0750, true);
        }
        $path = rtrim($runtime, '/') . '/cdr-repair.lock';
        $fh = @fopen($path, 'c+');
        if ($fh === false) {
            $this->respondError(503, 'repair_lock_unavailable', 'Unable to open CDR repair lock file.');
        }
        if (!flock($fh, LOCK_EX | LOCK_NB)) {
            fclose($fh);
            security::logEvent('cdr_repair_blocked', array('reason' => 'concurrent_repair'));
            $this->respondError(
                409,
                'repair_in_progress',
                'Another CDR repair operation is already in progress.'
            );
        }
        ftruncate($fh, 0);
        fwrite($fh, json_encode(array(
            'pid' => getmypid(),
            'started' => date('c'),
            'user' => (string)$f3->get('AUTH_USER')
        )));
        fflush($fh);
        return $fh;
    }

    private function releaseLock($fh)
    {
        if (is_resource($fh)) {
            flock($fh, LOCK_UN);
            fclose($fh);
        }
    }

    private function failDatabase(\PDOException $e, $phase)
    {
        security::logEvent('cdr_repair_error', array(
            'phase' => $phase,
            'sqlstate' => (string)$e->getCode()
        ));
        error_log('AutomasAPI CDR repair PDO failure phase=' . $phase . ' SQLSTATE=' . $e->getCode());
        $this->respondError(503, 'database_unavailable', 'Unable to complete CDR repair operation.');
    }

    private function failGeneric(Exception $e, $phase)
    {
        security::logEvent('cdr_repair_error', array(
            'phase' => $phase,
            'class' => get_class($e)
        ));
        error_log('AutomasAPI CDR repair failure phase=' . $phase);
        $this->respondError(500, 'repair_failed', 'CDR repair operation failed.');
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
