<?php

/**
 * Central security helpers for Automas API (PHP 7.4 compatible).
 */
class security {

    const JWT_LEEWAY_SECONDS = 60;
    const DEFAULT_MAX_BODY = 1048576;
    const DEFAULT_MAX_UPLOAD = 10485760;
    const DEFAULT_AUTH_ATTEMPTS = 5;
    const DEFAULT_AUTH_LOCK = 300;

    const PERM_READ = 'read';
    const PERM_WRITE = 'write';
    const PERM_SECRETS = 'secrets';
    const PERM_AMI = 'ami';
    const PERM_DIALPLAN = 'dialplan';
    const PERM_ADMIN = 'admin';
    const PERM_RELOAD = 'reload';
    const PERM_RECORDINGS = 'recordings';

    const CDR_REPORT_DEFAULT_MAX_DAYS = 92;
    const CDR_REPORT_LIMIT_MAX_DAYS = 366;

    /**
     * Merge Automas + Issabel configuration and fail closed on required security settings.
     *
     * Legacy ERP compatibility:
     * - Issabel AMI admin credentials (admin + amiadminpwd) authenticate API clients
     *   and drive AMI operations. No dedicated Automas AMI account is required.
     * - Dedicated Automas API credentials are optional.
     * - Dedicated DB credentials remain mandatory (never MySQL root).
     */
    public static function bootstrap($f3, $conf) {
        $missing = array();

        $dbUser = self::confVal($conf, array('automasapi_db_user', 'pbxapidbuser'));
        $dbPass = self::confVal($conf, array('automasapi_db_pass', 'pbxapidbpass'));
        if ($dbUser === '' || $dbPass === '') {
            $missing[] = 'automasapi_db_user/automasapi_db_pass';
        }

        $jwtSecret = self::confVal($conf, array('automasapi_jwt_secret', 'pbxapijwtsecret'));
        if ($jwtSecret === '') {
            $missing[] = 'automasapi_jwt_secret';
        }

        // Use the existing Issabel AMI admin account only (no dedicated Automas AMI user).
        $amiUser = self::confVal($conf, array('amiadminuser'), 'admin');
        if ($amiUser === '') {
            $amiUser = 'admin';
        }
        $amiPass = self::confVal($conf, array('amiadminpwd'));
        if ($amiPass === '') {
            $missing[] = 'amiadminpwd in /etc/issabel.conf';
        }

        // Optional dedicated API credentials (in addition to Issabel AMI login).
        $apiUser = self::confVal($conf, array('automasapi_auth_user', 'pbxapiauthuser'));
        $apiHash = self::confVal($conf, array('automasapi_auth_hash', 'pbxapiauthhash'));
        $apiPwd = self::confVal($conf, array('automasapi_auth_pwd', 'pbxapiauthpwd'));

        if (!empty($missing)) {
            throw new RuntimeException(
                'Automas API security configuration incomplete. Missing: ' . implode(', ', $missing)
            );
        }

        $jwtKey = base64_decode($jwtSecret, true);
        if ($jwtKey === false || strlen($jwtKey) < 32) {
            throw new RuntimeException(
                'automasapi_jwt_secret must contain at least 32 random bytes encoded as Base64'
            );
        }

        $runtime = self::confVal($conf, array('automasapi_runtime_dir'), '/var/lib/automasapi');
        $logDir = self::confVal($conf, array('automasapi_log_dir'), '/var/log/automasapi');
        $rateDir = $runtime . '/ratelimit';

        $f3->set('AUTOMASAPI_ROOT', self::confVal($conf, array('automasapi_root'), '/opt/automasapi'));
        $publicName = self::confVal($conf, array('automasapi_public_name'), 'pbxapi');
        $f3->set('PUBLIC_NAME', $publicName);
        $f3->set('PUBLIC_ROOT', self::confVal($conf, array('automasapi_public_root'), '/var/www/html/' . $publicName));
        $f3->set('AUTOMASAPI_RUNTIME', $runtime);
        $f3->set('AUTOMASAPI_LOG_DIR', $logDir);
        $f3->set('RATE_LIMIT_DIR', $rateDir);

        $f3->set('JWT_KEY', $jwtKey);
        $f3->set('JWT_EXPIRES', self::confInt($conf, array('automasapi_jwt_expires', 'pbxapijwtexpires'), 3600, 60));
        $f3->set('JWT_REFRESH_MULTIPLIER', self::confInt($conf, array('automasapi_jwt_refresh_mult', 'pbxapijwtrefreshmult'), 24, 2));

        $f3->set('DB_USER', $dbUser);
        $f3->set('DB_PASS', $dbPass);
        $f3->set('DB_HOST', self::confVal($conf, array('automasapi_db_host', 'pbxapidbhost'), 'localhost'));
        $f3->set('DB_PORT', self::confVal($conf, array('automasapi_db_port', 'pbxapidbport'), '3306'));
        $f3->set('DB_NAME', self::confVal($conf, array('automasapi_db_name', 'pbxapidbname'), 'asterisk'));
        $f3->set('CDR_DB_NAME', self::confVal($conf, array('automasapi_cdr_db_name', 'pbxapicdrdbname'), 'asteriskcdrdb'));
        $f3->set('CDR_DB_TIMEOUT', self::confInt($conf, array('automasapi_cdr_db_timeout'), 60, 5));

        // Narrow maintenance account used only for approved CDR ALTER repair (optional until repair is used).
        $maintUser = self::confVal($conf, array('automasapi_cdr_maint_db_user'));
        $maintPass = self::confVal($conf, array('automasapi_cdr_maint_db_pass'));
        $approvalToken = self::confVal($conf, array('automasapi_cdr_repair_approval_token'));
        if (self::isPlaceholderSecret($maintUser)) {
            $maintUser = '';
        }
        if (self::isPlaceholderSecret($maintPass)) {
            $maintPass = '';
        }
        if (self::isPlaceholderSecret($approvalToken)) {
            $approvalToken = '';
        }
        $f3->set('CDR_MAINT_DB_USER', $maintUser);
        $f3->set('CDR_MAINT_DB_PASS', $maintPass);
        $f3->set('CDR_REPAIR_APPROVAL_TOKEN', $approvalToken);

        // Read-only installer-managed account for direct PBX CDR reports.
        // Separate from the API and Go CDR accounts so report load is capped independently.
        $reportUser = self::confVal($conf, array('automasapi_cdr_report_db_user'));
        $reportPass = self::confVal($conf, array('automasapi_cdr_report_db_pass'));
        if (self::isPlaceholderSecret($reportUser) || strtolower($reportUser) === 'root') {
            $reportUser = '';
        }
        if (self::isPlaceholderSecret($reportPass)) {
            $reportPass = '';
        }
        $f3->set('CDR_REPORT_DB_USER', $reportUser);
        $f3->set('CDR_REPORT_DB_PASS', $reportPass);
        $f3->set('CDR_REPORT_MAX_DAYS', min(
            self::CDR_REPORT_LIMIT_MAX_DAYS,
            self::confInt($conf, array('automasapi_cdr_report_max_days'), self::CDR_REPORT_DEFAULT_MAX_DAYS, 1)
        ));
        $f3->set('CDR_RECORDING_DIR', rtrim(self::confVal(
            $conf,
            array('automasapi_cdr_recording_dir'),
            '/var/spool/asterisk/monitor'
        ), '/'));

        // Host-side maintenance enablement. Missing keys stay disabled. Installer
        // provisioning may enable the flag after creating secrets; ALTER still
        // requires an authenticated administrator and explicit client confirmation.
        $repairFlag = strtolower(self::confVal(
            $conf,
            array('automasapi_cdr_repair', 'pbxapicdrrepair'),
            'disabled'
        ));
        $f3->set(
            'CDR_REPAIR_ENABLED',
            in_array($repairFlag, array('enabled', '1', 'true', 'yes'), true)
        );

        $f3->set('API_AUTH_USER', $apiUser);
        $f3->set('API_AUTH_HASH', $apiHash);
        $f3->set('API_AUTH_PWD', $apiPwd);

        $f3->set('AMI_USER', $amiUser);
        $f3->set('AMI_PASS', $amiPass);
        $f3->set('MGRUSER', $amiUser);
        $f3->set('MGRPASS', $amiPass);

        $perms = self::parseList(
            self::confVal($conf, array('automasapi_permissions', 'pbxapipermissions')),
            array(
                self::PERM_READ, self::PERM_WRITE, self::PERM_SECRETS,
                self::PERM_AMI, self::PERM_DIALPLAN, self::PERM_ADMIN, self::PERM_RELOAD,
                self::PERM_RECORDINGS
            )
        );
        $f3->set('API_DEFAULT_PERMISSIONS', $perms);

        // Authenticated clients receive secrets by default (ERP/WebRTC compatibility).
        // Optional opt-out: automasapi_redact_secrets=1
        $redact = self::confVal($conf, array('automasapi_redact_secrets', 'pbxapiredactsecrets'), '0');
        $f3->set('REDACT_SECRETS_DEFAULT', ($redact === '1' || strtolower($redact) === 'true'));

        $cors = self::parseList(self::confVal($conf, array('automasapi_cors_origins', 'pbxapicorsorigins')), array());
        $f3->set('CORS_ORIGINS', $cors);

        $ips = self::parseList(self::confVal($conf, array('automasapi_allowed_ips', 'pbxapiallowedips')), array());
        $f3->set('ALLOWED_IPS', $ips);
        $ipFilter = strtolower(self::confVal($conf, array('automasapi_ip_filter'), ''));
        if ($ipFilter === '') {
            // Legacy installs with a populated allowlist keep enforcement after upgrade.
            $ipFilter = count($ips) > 0 ? 'enabled' : 'disabled';
        }
        $f3->set('IP_FILTER_ENABLED', in_array($ipFilter, array('enabled', '1', 'true', 'yes'), true));

        $f3->set('ENABLE_HELP', self::confVal($conf, array('automasapi_enable_help', 'pbxapienablehelp'), '0') === '1');
        $f3->set('AUTH_MAX_ATTEMPTS', self::confInt($conf, array('automasapi_auth_max_attempts', 'pbxapiauthmaxattempts'), self::DEFAULT_AUTH_ATTEMPTS, 1));
        $f3->set('AUTH_LOCK_SECONDS', self::confInt($conf, array('automasapi_auth_lock_seconds', 'pbxapiauthlockseconds'), self::DEFAULT_AUTH_LOCK, 30));
        $f3->set('MAX_BODY_SIZE', self::confInt($conf, array('automasapi_max_body_size', 'pbxapimaxbodysize'), self::DEFAULT_MAX_BODY, 1024));
        $f3->set('MAX_UPLOAD_SIZE', self::confInt($conf, array('automasapi_max_upload_size', 'pbxapimaxuploadsize'), self::DEFAULT_MAX_UPLOAD, 1024));
        $f3->set('ALLOW_LEGACY_GET_RENEW', self::confVal($conf, array('automasapi_allow_legacy_get_renew'), '1') !== '0');
        $f3->set('ORIGINATE_CONTEXTS', self::parseList(self::confVal($conf, array('automasapi_originate_contexts')), array()));
        $f3->set('REQUIRE_HTTPS', self::confVal($conf, array('automasapi_require_https'), '0') === '1');

        self::enforceHttps($f3);
        self::enforceRequestSizeLimits($f3);
        self::enforceIpAllowlist($f3);
        self::applyCors($f3);
    }

    public static function confVal($conf, $keys, $default = '') {
        foreach ((array)$keys as $key) {
            if (isset($conf[$key]) && $conf[$key] !== '') {
                return $conf[$key];
            }
        }
        return $default;
    }

    public static function isPlaceholderSecret($value) {
        $value = trim((string)$value);
        return $value === '' || stripos($value, 'CHANGE_ME') === 0;
    }

    public static function confInt($conf, $keys, $default, $min = null) {
        $raw = self::confVal($conf, $keys, (string)$default);
        $val = intval($raw);
        if ($min !== null && $val < $min) {
            return $min;
        }
        return $val;
    }

    public static function parseList($value, $default) {
        if ($value === null || $value === '') {
            return $default;
        }
        $parts = preg_split('/\s*,\s*/', trim((string)$value));
        $out = array();
        foreach ($parts as $p) {
            if ($p !== '') {
                $out[] = $p;
            }
        }
        return count($out) ? $out : $default;
    }

    public static function isHttpsRequest() {
        if (!empty($_SERVER['HTTPS']) && strtolower((string)$_SERVER['HTTPS']) !== 'off') {
            return true;
        }
        if (!empty($_SERVER['SERVER_PORT']) && (string)$_SERVER['SERVER_PORT'] === '443') {
            return true;
        }
        if (!empty($_SERVER['HTTP_X_FORWARDED_PROTO'])
            && strtolower((string)$_SERVER['HTTP_X_FORWARDED_PROTO']) === 'https'
            && !empty($_SERVER['REMOTE_ADDR'])
            && in_array($_SERVER['REMOTE_ADDR'], array('127.0.0.1', '::1'), true)
        ) {
            return true;
        }
        return false;
    }

    public static function enforceHttps($f3) {
        if (!$f3->get('REQUIRE_HTTPS')) {
            return;
        }
        if (self::isHttpsRequest()) {
            return;
        }
        self::logEvent('rejected_request', array('reason' => 'https_required'));
        header($_SERVER['SERVER_PROTOCOL'] . ' 403 Forbidden', true, 403);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array(
            'status' => 'fail',
            'errors' => array(array('status' => '403', 'detail' => 'HTTPS is required'))
        ));
        die();
    }

    public static function safeSqlIdent($name) {
        $name = (string)$name;
        if ($name !== '' && preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/', $name)) {
            return $name;
        }
        return false;
    }

    /**
     * Allow queue/detail keywords that may contain hyphens.
     * Rejects quotes, spaces and other SQL metacharacters.
     */
    public static function safeSqlKeyword($name) {
        $name = (string)$name;
        if ($name !== '' && preg_match('/^[A-Za-z0-9_-]+$/', $name)) {
            return $name;
        }
        return false;
    }

    public static function enforceRequestSizeLimits($f3) {
        $max = intval($f3->get('MAX_BODY_SIZE'));
        $cl = isset($_SERVER['CONTENT_LENGTH']) ? intval($_SERVER['CONTENT_LENGTH']) : 0;
        if ($cl > $max) {
            self::logEvent('rejected_request', array(
                'reason' => 'body_too_large',
                'content_length' => $cl,
                'max' => $max
            ));
            header($_SERVER['SERVER_PROTOCOL'] . ' 413 Payload Too Large', true, 413);
            header('Content-Type: application/json;charset=utf-8');
            echo json_encode(array(
                'status' => 'fail',
                'errors' => array(array('status' => '413', 'detail' => 'Request body exceeds size limit'))
            ));
            die();
        }
    }

    public static function enforceIpAllowlist($f3) {
        if (!$f3->get('IP_FILTER_ENABLED')) {
            return;
        }
        $allowed = $f3->get('ALLOWED_IPS');
        if (!is_array($allowed) || count($allowed) === 0) {
            return;
        }
        $ip = self::clientIp();
        if (self::isLocalAddress($ip) || self::ipAllowed($ip, $allowed)) {
            return;
        }
        self::logEvent('authorization_failure', array(
            'reason' => 'ip_not_allowed',
            'ip' => $ip
        ));
        header($_SERVER['SERVER_PROTOCOL'] . ' 403 Forbidden', true, 403);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array(
            'status' => 'fail',
            'errors' => array(array('status' => '403', 'detail' => 'Client address is not permitted'))
        ));
        die();
    }

    public static function isLocalAddress($ip) {
        return in_array((string)$ip, array('127.0.0.1', '::1'), true);
    }

    public static function clientIp() {
        if (!empty($_SERVER['REMOTE_ADDR'])) {
            return $_SERVER['REMOTE_ADDR'];
        }
        return '0.0.0.0';
    }

    public static function ipAllowed($ip, $allowed) {
        foreach ($allowed as $entry) {
            $entry = trim($entry);
            if ($entry === '') {
                continue;
            }
            if (strpos($entry, '/') !== false) {
                if (self::ipInCidr($ip, $entry)) {
                    return true;
                }
            } elseif (self::ipsEqual($ip, $entry)) {
                return true;
            }
        }
        return false;
    }

    public static function ipsEqual($left, $right) {
        $a = @inet_pton((string)$left);
        $b = @inet_pton((string)$right);
        return $a !== false && $b !== false && $a === $b;
    }

    public static function ipInCidr($ip, $cidr) {
        $parts = explode('/', $cidr, 2);
        if (count($parts) !== 2 || !ctype_digit((string)$parts[1])) {
            return false;
        }
        $subnet = $parts[0];
        $mask = intval($parts[1]);
        $ipBin = @inet_pton((string)$ip);
        $subnetBin = @inet_pton((string)$subnet);
        if ($ipBin === false || $subnetBin === false || strlen($ipBin) !== strlen($subnetBin)) {
            return false;
        }
        $max = strlen($ipBin) * 8;
        if ($mask < 0 || $mask > $max) {
            return false;
        }
        $bytes = intdiv($mask, 8);
        $bits = $mask % 8;
        if ($bytes > 0 && substr($ipBin, 0, $bytes) !== substr($subnetBin, 0, $bytes)) {
            return false;
        }
        if ($bits === 0) {
            return true;
        }
        $maskByte = (0xFF << (8 - $bits)) & 0xFF;
        return (ord($ipBin[$bytes]) & $maskByte) === (ord($subnetBin[$bytes]) & $maskByte);
    }

    public static function applyCors($f3) {
        $origins = $f3->get('CORS_ORIGINS');
        if (!is_array($origins) || count($origins) === 0) {
            $f3->clear('CORS.origin');
            return;
        }
        $requestOrigin = !empty($_SERVER['HTTP_ORIGIN']) ? $_SERVER['HTTP_ORIGIN'] : '';
        if ($requestOrigin !== '' && in_array($requestOrigin, $origins, true)) {
            $f3->set('CORS.origin', $requestOrigin);
            header('Vary: Origin');
        } else {
            $f3->clear('CORS.origin');
        }
    }

    /**
     * Validate login for optional dedicated API user or Issabel AMI admin credentials.
     * Returns array(user, method) on success, false on failure.
     */
    public static function authenticateUserPassword($user, $password, $f3) {
        if (!is_string($user) || !is_string($password) || $user === '' || $password === '') {
            return false;
        }

        // 1) Optional dedicated Automas API credentials
        $apiUser = (string)$f3->get('API_AUTH_USER');
        if ($apiUser !== '' && hash_equals($apiUser, $user)) {
            if (self::verifyApiPassword($password, $f3)) {
                return array('user' => $apiUser, 'method' => 'api_credentials');
            }
            return false;
        }

        // 2) Existing Issabel AMI admin (admin + amiadminpwd)
        $amiUser = (string)$f3->get('AMI_USER');
        $amiPass = (string)$f3->get('AMI_PASS');
        if ($amiUser !== '' && $amiPass !== ''
            && hash_equals($amiUser, $user)
            && hash_equals($amiPass, $password)) {
            return array('user' => $amiUser, 'method' => 'ami_credentials');
        }

        return false;
    }

    public static function verifyApiPassword($plain, $f3) {
        $hash = (string)$f3->get('API_AUTH_HASH');
        $legacy = (string)$f3->get('API_AUTH_PWD');
        if ($hash !== '') {
            return password_verify((string)$plain, $hash);
        }
        if ($legacy !== '') {
            return hash_equals($legacy, (string)$plain);
        }
        return false;
    }

    public static function rateLimitKey($bucket) {
        return preg_replace('/[^a-zA-Z0-9._-]/', '_', $bucket . '_' . self::clientIp());
    }

    public static function rateLimitDir() {
        $f3 = \Base::instance();
        $dir = $f3->exists('RATE_LIMIT_DIR') ? $f3->get('RATE_LIMIT_DIR') : '/var/lib/automasapi/ratelimit';
        if (!is_dir($dir)) {
            @mkdir($dir, 0700, true);
        }
        return $dir;
    }

    public static function isAuthLocked($f3) {
        $file = self::rateLimitDir() . '/' . self::rateLimitKey('auth') . '.json';
        if (!is_file($file)) {
            return false;
        }
        $raw = @file_get_contents($file);
        $data = $raw ? json_decode($raw, true) : null;
        if (!is_array($data)) {
            return false;
        }
        $lockUntil = isset($data['lock_until']) ? intval($data['lock_until']) : 0;
        return $lockUntil > time();
    }

    public static function registerAuthFailure($f3) {
        $file = self::rateLimitDir() . '/' . self::rateLimitKey('auth') . '.json';
        $data = array('failures' => 0, 'lock_until' => 0);
        if (is_file($file)) {
            $raw = @file_get_contents($file);
            $parsed = $raw ? json_decode($raw, true) : null;
            if (is_array($parsed)) {
                $data = $parsed;
            }
        }
        $data['failures'] = isset($data['failures']) ? intval($data['failures']) + 1 : 1;
        $max = intval($f3->get('AUTH_MAX_ATTEMPTS'));
        $lock = intval($f3->get('AUTH_LOCK_SECONDS'));
        if ($data['failures'] >= $max) {
            $data['lock_until'] = time() + $lock;
            $data['failures'] = 0;
        }
        @file_put_contents($file, json_encode($data), LOCK_EX);
        @chmod($file, 0600);
    }

    public static function clearAuthFailures($f3) {
        $file = self::rateLimitDir() . '/' . self::rateLimitKey('auth') . '.json';
        if (is_file($file)) {
            @unlink($file);
        }
    }

    /**
     * Audit label for a submitted login name. Known accounts are named; anything else
     * (typos, pasted passwords, probes) becomes a keyed fingerprint so it is never stored.
     */
    public static function auditUserLabel($user, $f3) {
        if (!is_string($user) || $user === '') {
            return 'none';
        }
        foreach (array('API_AUTH_USER', 'AMI_USER') as $key) {
            $known = (string)$f3->get($key);
            if ($known !== '' && hash_equals($known, $user)) {
                return $known;
            }
        }
        $key = (string)$f3->get('JWT_KEY');
        return 'unknown:' . substr(hash_hmac('sha256', $user, $key !== '' ? $key : 'automasapi'), 0, 12);
    }

    public static function scrubLogValue($value) {
        $value = preg_replace('/[\x00-\x1F\x7F]+/', ' ', (string)$value);
        $value = preg_replace('/\bBearer\s+\S+/i', 'Bearer [redacted]', $value);
        $value = preg_replace('/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*/', '[redacted]', $value);
        $value = preg_replace('/[A-Za-z0-9+\/_-]{40,}={0,2}/', '[redacted]', $value);
        return substr($value, 0, 200);
    }

    public static function logEvent($type, $context = array()) {
        $safe = array();
        foreach ($context as $k => $v) {
            $lk = strtolower((string)$k);
            if (preg_match('/pass|secret|token|authorization|credential|pwd|hash|pin|register|cookie|session|jwt|api_?key/', $lk)) {
                $safe[$k] = '[redacted]';
                continue;
            }
            if (is_scalar($v)) {
                $safe[$k] = self::scrubLogValue($v);
            } else {
                $safe[$k] = '[complex]';
            }
        }
        $line = sprintf(
            '[%s] AutomasAPI type=%s ip=%s %s',
            date('c'),
            preg_replace('/[^a-z0-9_]/', '', strtolower($type)),
            self::clientIp(),
            json_encode($safe)
        );
        error_log($line);

        $f3 = \Base::instance();
        $logDir = $f3->exists('AUTOMASAPI_LOG_DIR') ? $f3->get('AUTOMASAPI_LOG_DIR') : '/var/log/automasapi';
        if (!is_dir($logDir)) {
            @mkdir($logDir, 0750, true);
        }
        $logFile = rtrim($logDir, '/') . '/security.log';
        @file_put_contents($logFile, $line . PHP_EOL, FILE_APPEND | LOCK_EX);
        @chmod($logFile, 0640);
    }

    public static function requirePermission($f3, $permission) {
        $perms = $f3->get('AUTH_PERMISSIONS');
        if (!is_array($perms)) {
            $perms = array();
        }
        if (in_array(self::PERM_ADMIN, $perms, true) || in_array($permission, $perms, true)) {
            return true;
        }
        self::logEvent('authorization_failure', array(
            'reason' => 'missing_permission',
            'required' => $permission,
            'user' => (string)$f3->get('AUTH_USER')
        ));
        header($_SERVER['SERVER_PROTOCOL'] . ' 403 Forbidden', true, 403);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array(
            'status' => 'fail',
            'errors' => array(array(
                'status' => '403',
                'detail' => 'Insufficient permissions for this operation',
                'source' => $permission
            ))
        ));
        die();
    }

    public static function hasPermission($f3, $permission) {
        $perms = $f3->get('AUTH_PERMISSIONS');
        if (!is_array($perms)) {
            return false;
        }
        return in_array(self::PERM_ADMIN, $perms, true) || in_array($permission, $perms, true);
    }

    public static function requireMethodPermission($f3, $httpMethod) {
        $method = strtoupper((string)$httpMethod);
        if ($method === 'GET' || $method === 'HEAD' || $method === 'OPTIONS') {
            self::requirePermission($f3, self::PERM_READ);
            return;
        }
        self::requirePermission($f3, self::PERM_WRITE);
    }

    public static function redactSecrets($data, $allowSecrets = false) {
        if ($allowSecrets || !is_array($data)) {
            return $data;
        }
        $secretKeywords = array(
            'secret', 'password', 'passwd', 'pin', 'md5secret',
            'remote_secret', 'auth', 'fcode_pass', 'feature_code_password'
        );
        foreach ($data as $key => $value) {
            $lk = strtolower((string)$key);
            if (in_array($lk, $secretKeywords, true)) {
                $data[$key] = '[redacted]';
                continue;
            }
            if ($lk === 'register' && is_string($value) && $value !== '') {
                $data[$key] = self::redactRegisterString($value);
                continue;
            }
            if (($lk === 'peer' || $lk === 'user' || $lk === 'pjsip') && is_array($value)) {
                $data[$key] = self::redactSecrets($value, false);
                continue;
            }
            if (is_array($value)) {
                $data[$key] = self::redactSecrets($value, false);
            }
        }
        return $data;
    }

    public static function redactRegisterString($register) {
        if (preg_match('/^([^:]+):([^@]+)@(.+)$/', $register, $m)) {
            return $m[1] . ':[redacted]@' . $m[3];
        }
        return '[redacted]';
    }

    /**
     * Secrets are returned to authenticated clients by default (ERP compatibility).
     * Redaction applies only when automasapi_redact_secrets=1, unless include_secrets=1.
     */
    public static function wantsSecrets($f3) {
        if ($f3->get('REDACT_SECRETS_DEFAULT')) {
            if (!self::hasPermission($f3, self::PERM_SECRETS)) {
                return false;
            }
            $flag = $f3->get('GET.include_secrets');
            return ($flag === '1' || $flag === 1 || $flag === true || $flag === 'true');
        }
        // Default compatibility mode: authenticated callers receive secrets.
        return true;
    }

    public static function safeFilename($name) {
        $name = basename(str_replace("\0", '', (string)$name));
        $name = preg_replace('/[^a-zA-Z0-9._-]+/', '', $name);
        $name = ltrim($name, '.');
        if ($name === '' || $name === '.' || $name === '..') {
            return '';
        }
        return $name;
    }

    public static function safeCategory($category) {
        $category = trim((string)$category);
        if ($category === '' || strtolower($category) === 'default') {
            return 'default';
        }
        $category = mb_ereg_replace('([^\w\d\-_])', '', $category);
        $category = mb_ereg_replace('([\.]{2,})', '', $category);
        $category = preg_replace('/_+/', '_', $category);
        if ($category === '' || $category === '.' || $category === '..') {
            return '';
        }
        if (strpos($category, '/') !== false || strpos($category, '\\') !== false) {
            return '';
        }
        return $category;
    }

    public static function resolveUnderBase($baseDir, $relativePath) {
        $baseDir = rtrim($baseDir, '/');
        $baseReal = realpath($baseDir);
        if ($baseReal === false || !is_dir($baseReal)) {
            return false;
        }
        $relativePath = ltrim(str_replace('\\', '/', (string)$relativePath), '/');
        if ($relativePath === '' || strpos($relativePath, '..') !== false) {
            return false;
        }
        $candidate = $baseReal . '/' . $relativePath;
        $parent = dirname($candidate);
        if (!is_dir($parent)) {
            $parentReal = realpath($parent);
            if ($parentReal === false) {
                return false;
            }
            if (strpos($parentReal, $baseReal) !== 0) {
                return false;
            }
            return $parentReal . '/' . basename($candidate);
        }
        if (file_exists($candidate)) {
            $real = realpath($candidate);
            if ($real === false) {
                return false;
            }
            if ($real !== $baseReal && strpos($real, $baseReal . DIRECTORY_SEPARATOR) !== 0
                && strpos($real, $baseReal . '/') !== 0) {
                return false;
            }
            return $real;
        }
        $parentReal = realpath($parent);
        if ($parentReal === false || ($parentReal !== $baseReal && strpos($parentReal, $baseReal . DIRECTORY_SEPARATOR) !== 0
            && strpos($parentReal, $baseReal . '/') !== 0)) {
            return false;
        }
        return $parentReal . '/' . basename($candidate);
    }

    public static function isWavUpload($path) {
        if (!is_string($path) || $path === '' || !is_file($path) || !is_readable($path)) {
            return false;
        }
        $fh = @fopen($path, 'rb');
        if ($fh === false) {
            return false;
        }
        $header = fread($fh, 12);
        fclose($fh);
        return is_string($header)
            && strlen($header) === 12
            && substr($header, 0, 4) === 'RIFF'
            && substr($header, 8, 4) === 'WAVE';
    }

    public static function runSoxConvert($inputWav, $outputWav) {
        $sox = '/usr/bin/sox';
        if (!is_executable($sox)) {
            $sox = 'sox';
        }
        $cmd = $sox . ' ' . escapeshellarg($inputWav)
            . ' -c 1 -r 8000 -b 16 ' . escapeshellarg($outputWav);
        $output = array();
        $code = 0;
        exec($cmd, $output, $code);
        return $code === 0 && is_file($outputWav);
    }

    public static function allowedTechTable($tech) {
        $tech = strtolower(trim((string)$tech));
        $map = array(
            'sip' => 'sip',
            'pjsip' => 'sip',
            'iax' => 'iax',
            'iax2' => 'iax',
            'dahdi' => 'dahdi'
        );
        return isset($map[$tech]) ? $map[$tech] : false;
    }

    public static function filterWritableFields($input, $allowedHumanFields) {
        if (!is_array($input) || !is_array($allowedHumanFields)) {
            return array();
        }
        $allowed = array_fill_keys($allowedHumanFields, true);
        $out = array();
        foreach ($input as $key => $value) {
            if (isset($allowed[$key])) {
                $out[$key] = $value;
            }
        }
        return $out;
    }

    /**
     * Load and merge /etc/automasapi/automasapi.conf with /etc/issabel.conf.
     */
    public static function loadMergedConfig() {
        $merged = array();
        if (is_file('/etc/issabel.conf')) {
            $merged = array_merge($merged, self::parseConfFile('/etc/issabel.conf'));
        }
        if (is_file('/etc/automasapi/automasapi.conf')) {
            $merged = array_merge($merged, self::parseConfFile('/etc/automasapi/automasapi.conf'));
        }
        return $merged;
    }

    public static function parseConfFile($file) {
        $result = array();
        $lines = file($file, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
        if ($lines === false) {
            throw new RuntimeException('Unable to read ' . $file);
        }
        foreach ($lines as $line) {
            $line = trim($line);
            if ($line === '' || $line[0] === '#' || $line[0] === ';') {
                continue;
            }
            $partes = explode('=', $line, 2);
            if (count($partes) !== 2) {
                continue;
            }
            $result[trim($partes[0])] = trim($partes[1]);
        }
        return $result;
    }
}
