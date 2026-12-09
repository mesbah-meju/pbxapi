<?php

/**
 * Compatibility entry for package-local / legacy layouts.
 * Production front controller is public/index.php → /opt/automasapi/bootstrap.php.
 */
putenv('AUTOMASAPI_ROOT=' . __DIR__);
require __DIR__ . '/bootstrap.php';
