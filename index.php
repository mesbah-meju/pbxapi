<?php

// completely customized by mesbah 


$f3=require('lib/base.php');
$f3->set('AUTOLOAD','models/; controllers/');
// Keep API responses as clean JSON (DEBUG=255 emits notices/warnings into the HTTP body).
$f3->set('DEBUG',0);
@ini_set('display_errors', '0');
@ini_set('html_errors', '0');

if(!is_file("/etc/issabel.conf")) {
    throw new RuntimeException('/etc/issabel.conf not found');
}

$data    = parse_conf("/etc/issabel.conf");
$dbpass  = $data['mysqlrootpwd'];
$mgrpass = $data['amiadminpwd'];

if(empty($data['pbxapijwtsecret'])) {
    throw new RuntimeException('Missing pbxapijwtsecret in /etc/issabel.conf');
}

$jwtKey = base64_decode($data['pbxapijwtsecret'], true);
if($jwtKey === false || strlen($jwtKey) < 32) {
    throw new RuntimeException('pbxapijwtsecret must contain at least 32 random bytes encoded as Base64');
}

$options = array(
    \PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION, // generic attribute
    \PDO::ATTR_PERSISTENT => TRUE,  // we want to use persistent connections
    \PDO::MYSQL_ATTR_COMPRESS => TRUE, // MySQL-specific attribute
);

$f3->set('MGRPASS',$mgrpass);
$f3->set('DB', new DB\SQL( 'mysql:host=localhost;port=3306;dbname=asterisk', 'root', $dbpass, $options));

$cdrOptions = $options;
$cdrOptions[\PDO::ATTR_TIMEOUT] = 5;
$cdrOptions[\PDO::ATTR_EMULATE_PREPARES] = false;
$f3->set('CDR_DB_FACTORY', function() use ($dbpass, $cdrOptions) {
    return new \PDO(
        'mysql:host=localhost;port=3306;dbname=asteriskcdrdb',
        'root',
        $dbpass,
        $cdrOptions
    );
});

$f3->set('JWT_KEY', $jwtKey);
$f3->set('JWT_EXPIRES', 60 * 60);

$f3->route('GET /cdr/records', 'cdr->records');
$f3->route('GET /cdr/latest', 'cdr->latest');
$f3->route('GET /cdr/schema', 'cdr->schema');

$f3->route('GET /cdr/db-repair/status', 'cdrrepair->status');
$f3->route('POST /cdr/db-repair', 'cdrrepair->repair');

$f3->route('GET /','help->display');

$f3->map('/@controller','@controller');
$f3->map('/@controller/@id','@controller');

$f3->route('GET /@controller/search/@term','@controller->search');

$f3->run();

function parse_conf($file) {
    $result = array();
    $lines = file($file, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);

    if($lines === false) {
        throw new RuntimeException("Unable to read $file");
    }

    foreach($lines as $line) {
        $line = trim($line);

        if($line === '' || $line[0] === '#' || $line[0] === ';') {
            continue;
        }

        $partes = explode('=', $line, 2);
        if(count($partes) !== 2) {
            continue;
        }

        $result[trim($partes[0])] = trim($partes[1]);
    }

    return $result;
}