
<?php

class cdrrepair
{
    private function db($f3)
    {
        $factory = $f3->get('CDR_DB_FACTORY');
        return $factory();
    }

    public function status($f3)
    {
        try {
            $db = $this->db($f3);

            $pk = $db->query(
                "SHOW KEYS FROM cdr WHERE Key_name = 'PRIMARY'"
            )->fetchAll(PDO::FETCH_ASSOC);

            $id = $db->query(
                "SHOW COLUMNS FROM cdr LIKE 'id'"
            )->fetchAll(PDO::FETCH_ASSOC);

            if ($pk) {
                $message = 'Already Fixed.';
                $fixable = false;
            } elseif ($id) {
                $message = 'ID column exists. Manual review required.';
                $fixable = false;
            } else {
                $message = 'CDR table needs a primary key.';
                $fixable = true;
            }

            header('Content-Type: text/html; charset=utf-8');

            echo '<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<title>CDR Database Repair</title>
<style>
body {
    font-family: Arial, sans-serif;
    background: #f4f6f9;
    padding: 50px 15px;
}
.card {
    max-width: 440px;
    margin: auto;
    background: white;
    padding: 30px;
    border-radius: 12px;
    box-shadow: 0 4px 20px #0001;
}
button {
    background: #2563eb;
    color: white;
    border: 0;
    padding: 12px 20px;
    border-radius: 6px;
    cursor: pointer;
}
</style>
</head>
<body>
<div class="card">
<h2>CDR Database Repair</h2>
<p>' . htmlspecialchars($message, ENT_QUOTES, 'UTF-8') . '</p>';

            if ($fixable) {
                echo '<p>Back up the CDR database and schedule maintenance before repair.</p>
<form method="POST" action="/pbxapi/cdr/db-repair"
onsubmit="return confirm(\'Proceed with CDR table repair?\')">
<button type="submit">Fix Database</button>
</form>';
            }

            echo '</div></body></html>';

        } catch (Throwable $e) {
            http_response_code(500);
            echo 'Database inspection failed.';
            error_log($e->getMessage());
        }
    }

    public function repair($f3)
    {
        header('Content-Type: text/plain; charset=utf-8');

        try {
            $db = $this->db($f3);

            $pk = $db->query(
                "SHOW KEYS FROM cdr WHERE Key_name = 'PRIMARY'"
            )->fetchAll();

            if ($pk) {
                exit('Primary key already exists.');
            }

            $id = $db->query(
                "SHOW COLUMNS FROM cdr LIKE 'id'"
            )->fetchAll();

            if ($id) {
                exit('ID column already exists. No changes made.');
            }

            $db->exec(
                "ALTER TABLE cdr ADD COLUMN id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY FIRST"
            );

            echo 'CDR database repaired successfully.';

        } catch (Throwable $e) {
            http_response_code(500);
            error_log($e->getMessage());
            echo 'Database repair failed. Check server logs.';
        }
    }
}
