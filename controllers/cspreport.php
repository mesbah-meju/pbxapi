<?php
/* Automas API — Content-Security-Policy-Report-Only collector (unauthenticated, write-only, bounded). */

class cspreport {

    const MAX_BODY = 16384;
    const MAX_REPORTS_PER_MINUTE = 60;
    const MAX_LOG_BYTES = 1048576;

    function post($f3) {
        $body = (string)$f3->get('BODY');
        if ($body !== '' && strlen($body) <= self::MAX_BODY && $this->withinRate()) {
            $data = json_decode($body, true);
            if (is_array($data)) {
                $reports = isset($data['csp-report']) ? array($data['csp-report']) : $data;
                $written = 0;
                foreach ($reports as $report) {
                    if ($written >= 10 || !is_array($report)) {
                        continue;
                    }
                    if (isset($report['body']) && is_array($report['body'])) {
                        $report = $report['body'];
                    }
                    $this->record($f3, $report);
                    $written++;
                }
            }
        }
        header($_SERVER['SERVER_PROTOCOL'] . ' 204 No Content', true, 204);
        die();
    }

    protected function field($report, $keys) {
        foreach ($keys as $key) {
            if (isset($report[$key]) && is_scalar($report[$key])) {
                return (string)$report[$key];
            }
        }
        return '';
    }

    protected function cleanUri($uri) {
        $uri = (string)$uri;
        if ($uri === '' || preg_match('/^[a-z-]+$/i', $uri)) {
            return substr($uri, 0, 32);
        }
        $parts = @parse_url($uri);
        if (!is_array($parts)) {
            return '[invalid]';
        }
        $out = '';
        if (isset($parts['scheme'])) {
            $out .= $parts['scheme'] . ':';
        }
        if (isset($parts['host'])) {
            $out .= '//' . $parts['host'] . (isset($parts['port']) ? ':' . intval($parts['port']) : '');
        }
        if (isset($parts['path'])) {
            $out .= $parts['path'];
        }
        return substr(preg_replace('/[^A-Za-z0-9._~:\/@+-]/', '_', $out), 0, 200);
    }

    protected function record($f3, $report) {
        $line = sprintf(
            '[%s] ip=%s directive=%s blocked=%s document=%s source=%s line=%d disposition=%s',
            date('c'),
            security::clientIp(),
            preg_replace('/[^a-z-]/', '', strtolower($this->field($report, array('effective-directive', 'effectiveDirective', 'violated-directive')))),
            $this->cleanUri($this->field($report, array('blocked-uri', 'blockedURL'))),
            $this->cleanUri($this->field($report, array('document-uri', 'documentURL'))),
            $this->cleanUri($this->field($report, array('source-file', 'sourceFile'))),
            intval($this->field($report, array('line-number', 'lineNumber'))),
            preg_replace('/[^a-z-]/', '', strtolower($this->field($report, array('disposition'))))
        );
        $logDir = $f3->exists('AUTOMASAPI_LOG_DIR') ? $f3->get('AUTOMASAPI_LOG_DIR') : '/var/log/automasapi';
        $logFile = rtrim($logDir, '/') . '/csp-report.log';
        if (is_file($logFile) && @filesize($logFile) > self::MAX_LOG_BYTES) {
            @rename($logFile, $logFile . '.1');
        }
        @file_put_contents($logFile, $line . PHP_EOL, FILE_APPEND | LOCK_EX);
        @chmod($logFile, 0640);
    }

    protected function withinRate() {
        $file = security::rateLimitDir() . '/' . security::rateLimitKey('csp') . '.json';
        $now = time();
        $data = array('window' => $now, 'count' => 0);
        $raw = is_file($file) ? @file_get_contents($file) : false;
        $parsed = $raw ? json_decode($raw, true) : null;
        if (is_array($parsed) && isset($parsed['window']) && $now - intval($parsed['window']) < 60) {
            $data = array('window' => intval($parsed['window']), 'count' => intval($parsed['count']));
        }
        $data['count']++;
        @file_put_contents($file, json_encode($data), LOCK_EX);
        @chmod($file, 0600);
        return $data['count'] <= self::MAX_REPORTS_PER_MINUTE;
    }
}
