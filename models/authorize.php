<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2018 Issabel Foundation                                |
  +----------------------------------------------------------------------+
  | This program is free software: you can redistribute it and/or modify |
  | it under the terms of the GNU General Public License as published by |
  | the Free Software Foundation, either version 3 of the License, or    |
  | (at your option) any later version.                                  |
  +----------------------------------------------------------------------+
*/

use Firebase\JWT\JWT;

class authorize {

    /**
     * Validate Bearer JWT and populate AUTH_* hive values.
     * Returns decoded payload data object on success; never returns on failure.
     */
    function authorized($f3) {

        security::applyCors($f3);

        if (!$f3->exists('HEADERS.Authorization')) {
            security::logEvent('authorization_failure', array('reason' => 'missing_authorization_header'));
            $this->deny();
        }

        $header = trim((string)$f3->get('HEADERS.Authorization'));
        if (!preg_match('/^Bearer\s+(\S+)$/i', $header, $m)) {
            security::logEvent('authorization_failure', array('reason' => 'malformed_authorization_header'));
            $this->deny();
        }

        $jwt = $m[1];
        $key = $f3->get('JWT_KEY');
        if ($key === null || $key === '') {
            security::logEvent('authorization_failure', array('reason' => 'jwt_key_missing'));
            $this->deny();
        }

        // Tight clock skew only — never extend expired token lifetime.
        JWT::$leeway = security::JWT_LEEWAY_SECONDS;

        try {
            $data = JWT::decode($jwt, $key, array('HS256'));
        } catch (Exception $e) {
            $msg = $e->getMessage();
            if ($msg === 'Expired token') {
                header('Content-Type: application/json;charset=utf-8');
                echo '{"status":"expired"}';
                die();
            }
            security::logEvent('authorization_failure', array('reason' => 'invalid_token'));
            $this->deny();
        }

        $tokenType = '';
        if (isset($data->data) && isset($data->data->type)) {
            $tokenType = (string)$data->data->type;
        }
        if ($tokenType === 'refresh' || ($tokenType !== '' && $tokenType !== 'access')) {
            security::logEvent('authorization_failure', array('reason' => 'refresh_token_used_as_access'));
            $this->deny();
        }

        $perms = array();
        $name = '';
        if (isset($data->data)) {
            if (isset($data->data->name)) {
                $name = (string)$data->data->name;
            }
            if (isset($data->data->permissions) && is_array($data->data->permissions)) {
                foreach ($data->data->permissions as $p) {
                    $perms[] = (string)$p;
                }
            } elseif (isset($data->data->permissions) && is_object($data->data->permissions)) {
                foreach ((array)$data->data->permissions as $p) {
                    $perms[] = (string)$p;
                }
            }
        }

        // Tokens issued without explicit permissions get configured defaults
        // so existing ERP tokens remain usable after upgrade once re-issued.
        if (count($perms) === 0) {
            $defaults = $f3->get('API_DEFAULT_PERMISSIONS');
            $perms = is_array($defaults) ? $defaults : array();
        }

        $f3->set('AUTH_USER', $name);
        $f3->set('AUTH_PERMISSIONS', $perms);
        $f3->set('AUTH_TOKEN_DATA', $data);

        security::requireMethodPermission($f3, $f3->get('VERB'));

        return $data;
    }

    protected function deny() {
        header($_SERVER['SERVER_PROTOCOL'] . ' 403 Unauthorized', true, 403);
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array(
            'status' => 'fail',
            'errors' => array(array('status' => '403', 'detail' => 'Unauthorized'))
        ));
        die();
    }
}
