<?php

/**
 * Automas API application bootstrap (private tree: /opt/automasapi).
 * Invoked by the public front controller under the configured public directory.
 */

if (!defined('AUTOMASAPI_BOOTSTRAPPED')) {
    define('AUTOMASAPI_BOOTSTRAPPED', 1);
}

$automasRoot = getenv('AUTOMASAPI_ROOT');
if ($automasRoot === false || $automasRoot === '') {
    // Production default, with package-local fallbacks for non-installed layouts.
    $candidates = array(
        '/opt/automasapi',
        __DIR__,
        dirname(__DIR__) . '/automasapi',
    );
    $automasRoot = '/opt/automasapi';
    foreach ($candidates as $candidate) {
        if (is_file($candidate . '/lib/base.php')) {
            $automasRoot = $candidate;
            break;
        }
    }
}

$automasRoot = rtrim($automasRoot, '/');
if (!is_file($automasRoot . '/lib/base.php')) {
    http_response_code(500);
    header('Content-Type: application/json;charset=utf-8');
    echo json_encode(array(
        'status' => 'error',
        'errors' => array(array('status' => '500', 'detail' => 'Automas API application root is not available'))
    ));
    exit;
}

$f3 = require $automasRoot . '/lib/base.php';
$f3->set('AUTOLOAD', $automasRoot . '/models/; ' . $automasRoot . '/controllers/');
$f3->set('DEBUG', 0);
$f3->set('AUTOMASAPI_ROOT', $automasRoot);
@ini_set('display_errors', '0');
@ini_set('html_errors', '0');

$conf = security::loadMergedConfig();
if (empty($conf)) {
    throw new RuntimeException('No Automas/Issabel configuration found under /etc/automasapi or /etc/issabel.conf');
}

security::bootstrap($f3, $conf);

$options = array(
    \PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION,
    \PDO::ATTR_PERSISTENT => true,
    \PDO::MYSQL_ATTR_COMPRESS => true,
);

$dbHost = $f3->get('DB_HOST');
$dbPort = $f3->get('DB_PORT');
$dbName = $f3->get('DB_NAME');
$dbUser = $f3->get('DB_USER');
$dbPass = $f3->get('DB_PASS');
$cdrDbName = $f3->get('CDR_DB_NAME');

$f3->set('DB', new DB\SQL(
    'mysql:host=' . $dbHost . ';port=' . $dbPort . ';dbname=' . $dbName,
    $dbUser,
    $dbPass,
    $options
));

$cdrOptions = $options;
// CDR reads, bounds, aggregation and repair inspection use a dedicated timeout.
// Unrelated API database connections keep the default timeout.
$cdrTimeout = 60;
if ($f3->exists('CDR_DB_TIMEOUT')) {
    $cdrTimeout = intval($f3->get('CDR_DB_TIMEOUT'));
}
if ($cdrTimeout < 5) {
    $cdrTimeout = 5;
}
if ($cdrTimeout > 120) {
    $cdrTimeout = 120;
}
$cdrOptions[\PDO::ATTR_TIMEOUT] = $cdrTimeout;
$cdrOptions[\PDO::ATTR_EMULATE_PREPARES] = false;
$f3->set('CDR_DB_FACTORY', function () use ($dbHost, $dbPort, $cdrDbName, $dbUser, $dbPass, $cdrOptions) {
    return new \PDO(
        'mysql:host=' . $dbHost . ';port=' . $dbPort . ';dbname=' . $cdrDbName,
        $dbUser,
        $dbPass,
        $cdrOptions
    );
});

// Maintenance DB user: ALTER on asteriskcdrdb.cdr only — never the normal API account.
$maintUser = $f3->get('CDR_MAINT_DB_USER');
$maintPass = $f3->get('CDR_MAINT_DB_PASS');
if ($maintUser !== '' && $maintPass !== '') {
    $f3->set('CDR_MAINT_DB_FACTORY', function () use ($dbHost, $dbPort, $cdrDbName, $maintUser, $maintPass, $cdrOptions) {
        return new \PDO(
            'mysql:host=' . $dbHost . ';port=' . $dbPort . ';dbname=' . $cdrDbName,
            $maintUser,
            $maintPass,
            $cdrOptions
        );
    });
} else {
    $f3->clear('CDR_MAINT_DB_FACTORY');
}

// Direct PBX CDR reports: dedicated read-only account (SELECT + CREATE TEMPORARY TABLES),
// non-persistent so per-request temporary tables never leak between requests.
$reportUser = $f3->get('CDR_REPORT_DB_USER');
$reportPass = $f3->get('CDR_REPORT_DB_PASS');
if ($reportUser !== '' && $reportPass !== '') {
    $reportOptions = $cdrOptions;
    $reportOptions[\PDO::ATTR_PERSISTENT] = false;
    $reportOptions[\PDO::ATTR_DEFAULT_FETCH_MODE] = \PDO::FETCH_ASSOC;
    $f3->set('CDR_REPORT_DB_FACTORY', function () use ($dbHost, $dbPort, $cdrDbName, $reportUser, $reportPass, $reportOptions) {
        $lastError = null;
        foreach (array('utf8mb4', 'utf8') as $charset) {
            try {
                return new \PDO(
                    'mysql:host=' . $dbHost . ';port=' . $dbPort . ';dbname=' . $cdrDbName . ';charset=' . $charset,
                    $reportUser,
                    $reportPass,
                    $reportOptions
                );
            } catch (\PDOException $e) {
                $lastError = $e;
                // Only retry for an unsupported client charset; auth/limit errors fail immediately.
                if (stripos($e->getMessage(), 'charset') === false && stripos($e->getMessage(), 'character set') === false) {
                    break;
                }
            }
        }
        throw $lastError;
    });
} else {
    $f3->clear('CDR_REPORT_DB_FACTORY');
}

// Explicit deny-by-default routes (approved Automas API endpoints)
$f3->map('/authenticate', 'authenticate');
$f3->map('/authenticate/@id', 'authenticate');
$f3->route('POST /authenticate/renewtoken', 'authenticate->renew');
// Browser CSP report-only violations (no authentication; write-only and rate limited).
$f3->route('POST /cspreport', 'cspreport->post');

$f3->route('GET /cdr/records', 'cdr->records');
$f3->route('GET /cdr/latest', 'cdr->latest');
$f3->route('GET /cdr/bounds', 'cdr->bounds');
$f3->route('GET /cdr/schema', 'cdr->schema');
// Authenticated admin-only CDR repair. Not invoked by ordinary CDR reads.
$f3->route('GET /cdr/db-repair/status', 'cdrrepair->status');
$f3->route('POST /cdr/db-repair', 'cdrrepair->repair');
$f3->map('/cdr', 'cdr');

// Direct PBX CDR reports (read-only). Independent of the Go CDR /cdr/* contract above.
$f3->route('GET /callsummary', 'callsummary->get');
$f3->route('GET /calllogs', 'calllogs->get');
$f3->route('GET /callrecording', 'callrecording->get');
$f3->route('GET /calllivestatus', 'calllivestatus->get');

// JSON root for API clients; HTML landing is served by public/index.html via Apache.
if ($f3->get('ENABLE_HELP')) {
    $f3->route('GET /', 'help->display');
} else {
    $f3->route('GET /', function ($f3) {
        // Browsers receive the static landing page; API clients receive JSON.
        $accept = isset($_SERVER['HTTP_ACCEPT']) ? strtolower($_SERVER['HTTP_ACCEPT']) : '';
        $publicLanding = '';
        if (!empty($_SERVER['SCRIPT_FILENAME'])) {
            $publicLanding = rtrim(str_replace('\\', '/', dirname($_SERVER['SCRIPT_FILENAME'])), '/') . '/index.html';
        }
        if ($publicLanding === '' || !is_file($publicLanding)) {
            $publicName = 'pbxapi';
            if ($f3->exists('PUBLIC_NAME') && (string)$f3->get('PUBLIC_NAME') !== '') {
                $publicName = (string)$f3->get('PUBLIC_NAME');
            }
            $publicLanding = '/var/www/html/' . $publicName . '/index.html';
        }
        if (strpos($accept, 'text/html') !== false
            && strpos($accept, 'application/json') === false
            && is_file($publicLanding)) {
            header('Content-Type: text/html; charset=utf-8');
            readfile($publicLanding);
            die();
        }
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array(
            'status' => 'success',
            'results' => array(
                'service' => 'automasapi',
                'message' => 'Authorized access only'
            )
        ));
    });
}

$enabledControllers = array(
    'extensions',
    'trunks',
    'outboundroutes',
    'inboundroutes',
    'classofservice',
    'classofserviceadmin',
    'ringgroups',
    'queues',
    'manager',
    'blacklist',
    'callflow',
    'timeconditions',
    'timegroups',
    'ivr',
    'conferences',
    'recordings',
    'musiconhold',
    'systemrecordings',
    'parkinglots',
    'paging',
    'pinsets',
    'featurecodes',
    'languages',
    'announcements',
    'callback',
    'cidlookup',
    'customdestinations',
    'customextensions',
    'miscdestinations',
    'miscapplications',
    'mailboxes',
    'vmblast',
    'setcallerid',
    'queuepriorities',
    'recordingrules',
    'dynamicroutes',
    'dahdichanneldids',
    'routecongestionmessages',
    'modules',
    'allextensions',
    'alldestinations',
    'bosssecretary',
    'writequeuelog',
    'dialplaninjection',
    'disa',
);

foreach ($enabledControllers as $controller) {
    $f3->map('/' . $controller, $controller);
    $f3->map('/' . $controller . '/@id', $controller);
    $f3->route('GET /' . $controller . '/search/@term', $controller . '->search');
}

$f3->route('GET /extensions/statuses', 'extensions->statuses');

$f3->run();
