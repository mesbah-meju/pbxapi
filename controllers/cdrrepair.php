<?php

/**
 * Authenticated CDR schema repair for Automas API.
 * JSON only — no public HTML. Does not run during ordinary CDR reads.
 *
 * Compatible with the Go CDR service confirmation contract
 * (POST confirm=apply-cdr-schema-repair) while preserving Automas
 * JWT authorization, admin permission, maintenance DB credentials,
 * host-side repair enablement, and audit logging.
 */
class cdrrepair
{
    const CONFIRMATION_TOKEN = 'add-cdr-primary-key';
    const INDEX_CONFIRMATION_TOKEN = 'create-cdr-aggregation-indexes';
    const COMBINED_CONFIRMATION_TOKEN = 'apply-cdr-schema-repair';

    private $database = 'asteriskcdrdb';
    private $table = 'cdr';
    private $repairLock = null;

    public function __construct($f3)
    {
        security::applyCors($f3);
        header('Cache-Control: no-store');
        header('Content-Type: application/json;charset=utf-8');

        $auth = new authorize();
        $auth->authorized($f3);
        security::requirePermission($f3, security::PERM_ADMIN);

        if ($f3->exists('CDR_DB_NAME') && (string)$f3->get('CDR_DB_NAME') !== '') {
            $this->database = (string)$f3->get('CDR_DB_NAME');
        }

        set_time_limit(30);
    }

    /**
     * Indexes required by logical session aggregation and cursor retrieval.
     * A requirement is satisfied when any existing index already starts with the same columns.
     */
    private function requiredIndexes()
    {
        return array(
            array(
                'name' => 'idx_cdr_linkedid',
                'columns' => array('linkedid'),
                'purpose' => 'Incoming logical session aggregation by linkedid'
            ),
            array(
                'name' => 'idx_cdr_uniqueid',
                'columns' => array('uniqueid'),
                'purpose' => 'Outgoing attempt aggregation by uniqueid'
            ),
            array(
                'name' => 'idx_cdr_calldate',
                'columns' => array('calldate'),
                'purpose' => 'Call-date lookup and duration aggregation support'
            ),
            array(
                'name' => 'idx_cdr_id_cursor',
                'columns' => array('id'),
                'purpose' => 'Cursor-based after_id / until_id retrieval'
            )
        );
    }

    /**
     * GET /cdr/db-repair/status
     */
    public function status($f3)
    {
        try {
            $db = $this->readDb($f3);
            $inspection = $this->inspect($db);

            $pkFixable = $inspection['primary_key_state'] === 'primary_key_missing';
            $indexesFixable = count($inspection['missing_indexes']) > 0;
            $fixable = $pkFixable || $indexesFixable;
            $enabled = $this->repairReady($f3);

            if ($inspection['primary_key_state'] === 'primary_key_present' && !$indexesFixable) {
                $state = 'schema_ready';
                $message = 'Already Fixed.';
            } elseif ($inspection['primary_key_state'] === 'manual_review_required') {
                $state = 'manual_review_required';
                $message = 'ID column exists. Manual review required.';
                $fixable = $indexesFixable;
            } elseif ($pkFixable && $indexesFixable) {
                $state = 'primary_key_and_indexes_missing';
                $message = 'CDR table needs a primary key and aggregation indexes.';
            } elseif ($pkFixable) {
                $state = 'primary_key_missing';
                $message = 'CDR table needs a primary key.';
            } else {
                $state = 'aggregation_indexes_missing';
                $message = 'CDR table needs logical session aggregation indexes.';
            }

            $data = array(
                'state' => $state,
                'message' => $message,
                'repairable' => $fixable,
                'repair_enabled' => $enabled,
                'repair_endpoint' => $this->repairEndpoint($f3),
                'primary_key_state' => $inspection['primary_key_state'],
                'table_engine' => $inspection['table_engine'],
                'existing_indexes' => $inspection['existing_indexes'],
                'missing_indexes' => $inspection['missing_indexes'],
                'satisfied_indexes' => $inspection['satisfied_indexes']
            );
            if ($fixable && !$enabled) {
                $data['instructions'] = $this->disabledInstructions($f3);
            }
            if ($fixable && $enabled) {
                $data['confirmation_parameter'] = 'confirm=' . $this->requiredConfirmation($pkFixable, $indexesFixable);
            }

            security::logEvent('cdr_repair_status', array(
                'user' => (string)$f3->get('AUTH_USER'),
                'state' => $state,
                'repairable' => $fixable ? '1' : '0',
                'repair_enabled' => $enabled ? '1' : '0'
            ));

            $this->respond(200, array('success' => true, 'data' => $data));
        } catch (Throwable $e) {
            security::logEvent('cdr_repair_error', array(
                'phase' => 'status',
                'class' => get_class($e)
            ));
            error_log('CDR repair status inspection failed: ' . $e->getMessage());
            $this->respond(500, array(
                'success' => false,
                'error' => array(
                    'code' => 'inspection_failed',
                    'message' => 'Database inspection failed.'
                )
            ));
        }
    }

    /**
     * POST /cdr/db-repair
     */
    public function repair($f3)
    {
        $lock = null;
        if (!$this->repairEnabled($f3)) {
            security::logEvent('cdr_repair_blocked', array(
                'user' => (string)$f3->get('AUTH_USER'),
                'reason' => 'repair_disabled'
            ));
            $this->respond(403, array(
                'success' => false,
                'error' => array(
                    'code' => 'repair_disabled',
                    'message' => 'CDR schema repair is disabled on this server.'
                )
            ));
        }

        try {
            $input = $this->parseRepairInput($f3);
            $this->assertRepairApproval($f3, $input);
            $this->assertClientConfirmationPresent($f3, $input);

            $this->repairLock = $this->acquireLock($f3);
            $lock = $this->repairLock;
            $readDb = $this->readDb($f3);
            $inspection = $this->inspect($readDb);

            $pkMissing = $inspection['primary_key_state'] === 'primary_key_missing';
            $idPresent = $inspection['id_column_present'];
            $indexesMissing = count($inspection['missing_indexes']) > 0;

            if ($inspection['primary_key_state'] === 'manual_review_required' && !$indexesMissing) {
                security::logEvent('cdr_repair_blocked', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'manual_review_required'
                ));
                $this->respond(409, array(
                    'success' => false,
                    'error' => array(
                        'code' => 'manual_review_required',
                        'message' => 'ID column already exists. No changes made.'
                    ),
                    'data' => $this->indexReport($inspection, array(), array())
                ));
            }

            if (!$pkMissing && !$indexesMissing && $inspection['primary_key_state'] === 'primary_key_present') {
                security::logEvent('cdr_repair_noop', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'already_compatible'
                ));
                $this->respond(200, array(
                    'success' => true,
                    'data' => array_merge(
                        array('message' => 'CDR database already repaired.'),
                        $this->indexReport($inspection, array(), array())
                    )
                ));
            }

            $neededConfirm = $this->requiredConfirmation($pkMissing, $indexesMissing);
            if (!$this->confirmationAccepted($input, $pkMissing, $indexesMissing)
                && !$this->automasApprovalAccepted($f3, $input)) {
                security::logEvent('cdr_repair_blocked', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'confirmation_required'
                ));
                $this->respond(400, array(
                    'success' => false,
                    'error' => array(
                        'code' => 'confirmation_required',
                        'message' => 'Repair requires confirm=' . $neededConfirm . '.'
                    )
                ));
            }

            $db = $this->maintDb($f3);
            // Recheck under the maintenance connection before ALTER.
            $inspection = $this->inspect($db);
            $pkMissing = $inspection['primary_key_state'] === 'primary_key_missing';
            $idPresent = $inspection['id_column_present'];
            $indexesMissing = count($inspection['missing_indexes']) > 0;

            if (!$pkMissing && !$indexesMissing && $inspection['primary_key_state'] === 'primary_key_present') {
                security::logEvent('cdr_repair_noop', array(
                    'user' => (string)$f3->get('AUTH_USER'),
                    'reason' => 'became_compatible_before_alter'
                ));
                $this->respond(200, array(
                    'success' => true,
                    'data' => array_merge(
                        array('message' => 'CDR database already repaired.'),
                        $this->indexReport($inspection, array(), array())
                    )
                ));
            }

            // Large CDR tables can take several minutes to index online.
            set_time_limit(0);

            $created = array();
            $failed = array();
            $primaryKeyRepaired = false;

            if ($pkMissing) {
                if ($idPresent) {
                    $this->respond(409, array(
                        'success' => false,
                        'error' => array(
                            'code' => 'manual_review_required',
                            'message' => 'ID column already exists. No changes made.'
                        )
                    ));
                }
                $db->exec(
                    'ALTER TABLE `' . $this->table . '` ADD COLUMN `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY FIRST'
                );
                $primaryKeyRepaired = true;
                $inspection = $this->inspect($db);
            }

            foreach ($inspection['missing_indexes'] as $required) {
                $inspection = $this->inspect($db);
                if ($this->coveringIndex($inspection['existing_indexes'], $required['columns']) !== null) {
                    continue;
                }
                $result = $this->createIndex($db, $inspection, $required);
                if ($result['created']) {
                    $created[] = $result['index'];
                } else {
                    $failed[] = $result['index'];
                }
            }

            if (class_exists('cdr')) {
                cdr::invalidateSchemaCache();
            }

            $after = $this->inspect($db);
            $report = $this->indexReport($after, $created, $failed);
            $report['primary_key_repaired'] = $primaryKeyRepaired;
            $report['message'] = count($failed) === 0
                ? 'CDR database repaired successfully.'
                : 'CDR database repair completed with index failures.';

            security::logEvent(count($failed) === 0 ? 'cdr_repair_completed' : 'cdr_repair_failed', array(
                'user' => (string)$f3->get('AUTH_USER'),
                'primary_key_repaired' => $primaryKeyRepaired ? '1' : '0',
                'created_indexes' => (string)count($created),
                'failed_indexes' => (string)count($failed)
            ));

            $status = count($failed) === 0 ? 200 : 500;
            $this->respond($status, array(
                'success' => count($failed) === 0,
                'data' => $report
            ));
        } catch (Throwable $e) {
            security::logEvent('cdr_repair_error', array(
                'phase' => 'repair',
                'class' => get_class($e)
            ));
            error_log('CDR repair failed: ' . $e->getMessage());
            $this->respond(500, array(
                'success' => false,
                'error' => array(
                    'code' => 'repair_failed',
                    'message' => 'Database repair failed. Check server logs.'
                )
            ));
        } finally {
            $this->releaseLock($lock);
            $this->repairLock = null;
        }
    }

    private function repairEnabled($f3)
    {
        return $f3->get('CDR_REPAIR_ENABLED') === true;
    }

    private function repairReady($f3)
    {
        if (!$this->repairEnabled($f3)) {
            return false;
        }
        if (!$this->maintConfigured($f3)) {
            return false;
        }
        $token = (string)$f3->get('CDR_REPAIR_APPROVAL_TOKEN');
        return $token !== '';
    }

    private function maintConfigured($f3)
    {
        return is_callable($f3->get('CDR_MAINT_DB_FACTORY'));
    }

    private function disabledInstructions($f3)
    {
        $parts = array(
            'Schema repair is disabled or not fully configured on this server.',
            'The installer provisions the maintenance account and approval secret;',
            'set automasapi_cdr_repair=enabled in /etc/automasapi/automasapi.conf',
            'only when this host should allow confirmed admin repair.'
        );
        if ($this->repairEnabled($f3) && !$this->maintConfigured($f3)) {
            $parts[] = 'Maintenance database credentials are missing.';
        }
        if ($this->repairEnabled($f3) && (string)$f3->get('CDR_REPAIR_APPROVAL_TOKEN') === '') {
            $parts[] = 'Repair approval token is missing.';
        }
        return implode(' ', $parts);
    }

    private function repairEndpoint($f3)
    {
        return rtrim((string)$f3->get('BASE'), '/') . '/cdr/db-repair';
    }

    private function requiredConfirmation($pkMissing, $indexesMissing)
    {
        if ($pkMissing && $indexesMissing) {
            return self::COMBINED_CONFIRMATION_TOKEN;
        }
        if ($indexesMissing) {
            return self::INDEX_CONFIRMATION_TOKEN;
        }
        return self::CONFIRMATION_TOKEN;
    }

    private function confirmationAccepted($input, $pkMissing, $indexesMissing)
    {
        $confirm = isset($input['confirm']) ? (string)$input['confirm'] : '';
        if ($confirm === self::COMBINED_CONFIRMATION_TOKEN) {
            return true;
        }
        if ($pkMissing && $indexesMissing) {
            return false;
        }
        if ($indexesMissing) {
            return $confirm === self::INDEX_CONFIRMATION_TOKEN;
        }
        if ($pkMissing) {
            return $confirm === self::CONFIRMATION_TOKEN;
        }
        return $confirm === self::CONFIRMATION_TOKEN
            || $confirm === self::INDEX_CONFIRMATION_TOKEN;
    }

    /**
     * Preserve the earlier Automas JSON approval contract for operator tools
     * that send backup, maintenance, and approval_token fields.
     */
    private function automasApprovalAccepted($f3, $input)
    {
        $backup = $this->truthy(isset($input['confirm_backup_completed']) ? $input['confirm_backup_completed'] : null);
        $maint = $this->truthy(isset($input['confirm_maintenance_window']) ? $input['confirm_maintenance_window'] : null);
        $token = isset($input['approval_token']) ? (string)$input['approval_token'] : '';
        $expected = (string)$f3->get('CDR_REPAIR_APPROVAL_TOKEN');
        if (!$backup || !$maint || $token === '' || $expected === '') {
            return false;
        }
        return hash_equals($expected, $token);
    }

    private function assertRepairApproval($f3, $input)
    {
        $expected = (string)$f3->get('CDR_REPAIR_APPROVAL_TOKEN');
        if ($expected === '') {
            security::logEvent('cdr_repair_blocked', array('reason' => 'approval_token_not_configured'));
            $this->respond(503, array(
                'success' => false,
                'error' => array(
                    'code' => 'repair_not_configured',
                    'message' => 'CDR repair approval token is not configured on the server.'
                )
            ));
        }
        if (!$this->maintConfigured($f3)) {
            security::logEvent('cdr_repair_blocked', array('reason' => 'maint_db_not_configured'));
            $this->respond(503, array(
                'success' => false,
                'error' => array(
                    'code' => 'maintenance_database_unavailable',
                    'message' => 'CDR maintenance database credentials are not configured.'
                )
            ));
        }

        // A configured server secret is host-side prerequisite only. It is never
        // treated as client approval. The Go CDR service posts confirm= instead.
        if (isset($input['approval_token']) && (string)$input['approval_token'] !== '') {
            if (!hash_equals($expected, (string)$input['approval_token'])) {
                security::logEvent('cdr_repair_blocked', array(
                    'reason' => 'approval_rejected',
                    'user' => (string)$f3->get('AUTH_USER')
                ));
                $this->respond(403, array(
                    'success' => false,
                    'error' => array(
                        'code' => 'repair_approval_required',
                        'message' => 'A valid approval_token is required.'
                    )
                ));
            }
        }
    }

    /**
     * Require explicit client confirmation before any schema inspection lock or ALTER.
     * The configured server approval secret alone is not client approval.
     */
    private function assertClientConfirmationPresent($f3, $input)
    {
        $confirm = isset($input['confirm']) ? trim((string)$input['confirm']) : '';
        $knownConfirm = $confirm === self::COMBINED_CONFIRMATION_TOKEN
            || $confirm === self::CONFIRMATION_TOKEN
            || $confirm === self::INDEX_CONFIRMATION_TOKEN;
        if ($knownConfirm || $this->automasApprovalAccepted($f3, $input)) {
            return;
        }
        security::logEvent('cdr_repair_blocked', array(
            'user' => (string)$f3->get('AUTH_USER'),
            'reason' => 'confirmation_required'
        ));
        $this->respond(400, array(
            'success' => false,
            'error' => array(
                'code' => 'confirmation_required',
                'message' => 'Repair requires explicit client confirmation.'
            )
        ));
    }

    private function parseRepairInput($f3)
    {
        $input = array(
            'confirm' => $f3->get('POST.confirm'),
            'confirm_backup_completed' => $f3->get('POST.confirm_backup_completed'),
            'confirm_maintenance_window' => $f3->get('POST.confirm_maintenance_window'),
            'approval_token' => $f3->get('POST.approval_token')
        );

        $body = $f3->get('BODY');
        if (is_string($body) && trim($body) !== '') {
            $decoded = json_decode($body, true);
            if (is_array($decoded)) {
                foreach (array('confirm', 'confirm_backup_completed', 'confirm_maintenance_window', 'approval_token') as $key) {
                    if (array_key_exists($key, $decoded)) {
                        $input[$key] = $decoded[$key];
                    }
                }
            }
        }

        return $input;
    }

    private function truthy($value)
    {
        return $value === true || $value === 1 || $value === '1' || $value === 'true';
    }

    private function inspect($db)
    {
        $pk = $db->query(
            "SHOW KEYS FROM cdr WHERE Key_name = 'PRIMARY'"
        )->fetchAll(PDO::FETCH_ASSOC);

        $id = $db->query(
            "SHOW COLUMNS FROM cdr LIKE 'id'"
        )->fetchAll(PDO::FETCH_ASSOC);

        if ($pk) {
            $pkState = 'primary_key_present';
        } elseif ($id) {
            $pkState = 'manual_review_required';
        } else {
            $pkState = 'primary_key_missing';
        }

        $columns = array();
        foreach ($db->query('SHOW COLUMNS FROM cdr')->fetchAll(PDO::FETCH_ASSOC) as $column) {
            $columns[strtolower($column['Field'])] = $column['Field'];
        }

        $engine = $db->query(
            "SELECT ENGINE FROM information_schema.TABLES " .
            "WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'cdr'"
        )->fetchColumn();

        $existing = $this->existingIndexes($db);
        $missing = array();
        $satisfied = array();
        foreach ($this->requiredIndexes() as $required) {
            $available = true;
            foreach ($required['columns'] as $column) {
                if (!isset($columns[strtolower($column)])) {
                    $available = false;
                    break;
                }
            }
            if (!$available) {
                continue;
            }
            $cover = $this->coveringIndex($existing, $required['columns']);
            if ($cover !== null) {
                $satisfied[] = array(
                    'name' => $required['name'],
                    'columns' => $required['columns'],
                    'purpose' => $required['purpose'],
                    'covered_by' => $cover
                );
                continue;
            }
            $missing[] = $required;
        }

        return array(
            'primary_key_state' => $pkState,
            'id_column_present' => (bool)$id,
            'table_engine' => $engine === false || $engine === null ? null : (string)$engine,
            'columns' => $columns,
            'existing_indexes' => $existing,
            'missing_indexes' => $missing,
            'satisfied_indexes' => $satisfied
        );
    }

    private function existingIndexes($db)
    {
        $rows = $db->query('SHOW INDEX FROM cdr')->fetchAll(PDO::FETCH_ASSOC);
        $grouped = array();
        foreach ($rows as $row) {
            $name = $row['Key_name'];
            if (!isset($grouped[$name])) {
                $grouped[$name] = array(
                    'name' => $name,
                    'unique' => ((int)$row['Non_unique'] === 0),
                    'columns' => array()
                );
            }
            $seq = (int)$row['Seq_in_index'];
            $grouped[$name]['columns'][$seq] = $row['Column_name'];
        }

        $indexes = array();
        foreach ($grouped as $index) {
            ksort($index['columns']);
            $index['columns'] = array_values($index['columns']);
            $indexes[] = $index;
        }
        return $indexes;
    }

    private function coveringIndex($existing, $requiredColumns)
    {
        foreach ($existing as $index) {
            if (count($index['columns']) < count($requiredColumns)) {
                continue;
            }
            $matches = true;
            foreach ($requiredColumns as $offset => $column) {
                if (strcasecmp($index['columns'][$offset], $column) !== 0) {
                    $matches = false;
                    break;
                }
            }
            if ($matches) {
                return $index['name'];
            }
        }
        return null;
    }

    private function createIndex($db, $inspection, $required)
    {
        $name = $required['name'];
        $columns = $required['columns'];
        $report = array(
            'name' => $name,
            'columns' => $columns,
            'purpose' => $required['purpose']
        );

        foreach ($inspection['existing_indexes'] as $index) {
            if (strcasecmp($index['name'], $name) === 0) {
                $report['error'] = 'An index with this name already exists.';
                return array('created' => false, 'index' => $report);
            }
        }

        $quoted = array();
        foreach ($columns as $column) {
            $quoted[] = '`' . str_replace('`', '``', $column) . '`';
        }

        $engine = strtoupper((string)$inspection['table_engine']);
        $sql = 'ALTER TABLE `cdr` ADD INDEX `' . str_replace('`', '``', $name) . '` (' .
            implode(', ', $quoted) . ')';
        if ($engine === 'INNODB' || $engine === 'XTRADB') {
            $sql .= ', ALGORITHM=INPLACE, LOCK=NONE';
        } else {
            $report['error'] = 'Online index creation requires InnoDB for large CDR tables.';
            return array('created' => false, 'index' => $report);
        }

        try {
            $db->exec($sql);
            return array('created' => true, 'index' => $report);
        } catch (Throwable $e) {
            error_log('CDR index creation failed for ' . $name . ': ' . $e->getMessage());
            $report['error'] = 'Index creation failed.';
            return array('created' => false, 'index' => $report);
        }
    }

    private function indexReport($inspection, $created, $failed)
    {
        return array(
            'primary_key_state' => $inspection['primary_key_state'],
            'existing_indexes' => $inspection['existing_indexes'],
            'created_indexes' => $created,
            'failed_indexes' => $failed,
            'satisfied_indexes' => $inspection['satisfied_indexes'],
            'missing_indexes' => $inspection['missing_indexes']
        );
    }

    private function readDb($f3)
    {
        $factory = $f3->get('CDR_DB_FACTORY');
        if (!is_callable($factory)) {
            $this->respond(503, array(
                'success' => false,
                'error' => array(
                    'code' => 'database_unavailable',
                    'message' => 'CDR database connection is unavailable.'
                )
            ));
        }
        return $factory();
    }

    private function maintDb($f3)
    {
        $factory = $f3->get('CDR_MAINT_DB_FACTORY');
        if (!is_callable($factory)) {
            security::logEvent('cdr_repair_blocked', array('reason' => 'maint_db_not_configured'));
            $this->respond(503, array(
                'success' => false,
                'error' => array(
                    'code' => 'maintenance_database_unavailable',
                    'message' => 'CDR maintenance database credentials are not configured.'
                )
            ));
        }
        return $factory();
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
            $this->respond(503, array(
                'success' => false,
                'error' => array(
                    'code' => 'repair_lock_unavailable',
                    'message' => 'Unable to open CDR repair lock file.'
                )
            ));
        }
        if (!flock($fh, LOCK_EX | LOCK_NB)) {
            fclose($fh);
            security::logEvent('cdr_repair_blocked', array('reason' => 'concurrent_repair'));
            $this->respond(409, array(
                'success' => false,
                'error' => array(
                    'code' => 'repair_in_progress',
                    'message' => 'Another CDR repair operation is already in progress.'
                )
            ));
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

    private function respond($status, $response)
    {
        $this->releaseLock($this->repairLock);
        $this->repairLock = null;
        http_response_code($status);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode($response, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
        die();
    }
}
