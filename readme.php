<?php
// Public documentation endpoint disabled.
http_response_code(404);
header('Content-Type: application/json;charset=utf-8');
echo json_encode(array(
    'status' => 'fail',
    'errors' => array(array('status' => '404', 'detail' => 'Not found'))
));
