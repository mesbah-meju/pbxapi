<?php
/* Automas API authentication — Issabel AMI admin credentials + optional dedicated API user */

use Firebase\JWT\JWT;

class jwtauth {

    function __construct($f3) {
        security::applyCors($f3);
    }

    /**
     * Legacy clients renew via GET /authenticate/renewtoken?refresh_token=&access_token=
     * Preferred clients use POST /authenticate/renewtoken with JSON body.
     */
    function get($f3) {
        $id = (string)$f3->get('PARAMS.id');

        if ($id === 'renewtoken' || $id === 'refresh') {
            if (!$f3->get('ALLOW_LEGACY_GET_RENEW')) {
                header($_SERVER['SERVER_PROTOCOL'] . ' 405 Method Not Allowed', true, 405);
                header('Allow: POST');
                header('Content-Type: application/json;charset=utf-8');
                echo json_encode(array(
                    'status' => 'fail',
                    'errors' => array(array(
                        'status' => '405',
                        'detail' => 'Legacy GET renew disabled; use POST /authenticate/renewtoken'
                    ))
                ));
                die();
            }
            security::logEvent('legacy_get_token_renew', array(
                'warning' => 'tokens_may_appear_in_access_logs'
            ));
            $this->performRenew(
                $f3,
                $f3->get('GET.refresh_token'),
                $f3->get('GET.access_token')
            );
            return;
        }

        // Unauthenticated session token peek remains disabled.
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array('status' => 'unauthorized'));
        die();
    }

    function put($f3) {
        header($_SERVER['SERVER_PROTOCOL'] . ' 403 Forbidden', true, 403);
        die();
    }

    function delete($f3) {
        header($_SERVER['SERVER_PROTOCOL'] . ' 403 Forbidden', true, 403);
        die();
    }

    /**
     * Authenticate with Issabel AMI admin credentials or optional dedicated API credentials.
     * Response format preserved: access_token, expires_in, refresh_token, token_type.
     */
    function post($f3) {
        if (security::isAuthLocked($f3)) {
            security::logEvent('authentication_failure', array('reason' => 'rate_limited'));
            header($_SERVER['SERVER_PROTOCOL'] . ' 429 Too Many Requests', true, 429);
            header('Content-Type: application/json;charset=utf-8');
            echo json_encode(array(
                'status' => 'fail',
                'errors' => array(array('status' => '429', 'detail' => 'Too many authentication attempts'))
            ));
            die();
        }

        $input = json_decode($f3->get('BODY'), true);
        if (!is_array($input)) {
            $input = array();
        }

        $user = isset($input['user']) ? $input['user'] : $f3->get('POST.user');
        if ($user === null || $user === '') {
            $user = isset($input['username']) ? $input['username'] : $f3->get('POST.username');
        }
        $password = isset($input['password']) ? $input['password'] : $f3->get('POST.password');

        $auth = security::authenticateUserPassword($user, $password, $f3);
        if ($auth === false) {
            security::registerAuthFailure($f3);
            security::logEvent('authentication_failure', array(
                'reason' => 'invalid_credentials',
                'user' => security::auditUserLabel($user, $f3)
            ));
            header($_SERVER['SERVER_PROTOCOL'] . ' 403 Forbidden', true, 403);
            die();
        }

        security::clearAuthFailures($f3);
        security::logEvent('authentication_success', array(
            'user' => $auth['user'],
            'method' => $auth['method']
        ));

        $time = time();
        $key = $f3->get('JWT_KEY');
        $exp = intval($f3->get('JWT_EXPIRES'));
        $refreshMult = intval($f3->get('JWT_REFRESH_MULTIPLIER'));
        $permissions = $f3->get('API_DEFAULT_PERMISSIONS');
        if (!is_array($permissions)) {
            $permissions = array();
        }

        $token = array(
            'iat' => $time,
            'exp' => $time + $exp,
            'data' => array(
                'type' => 'access',
                'name' => $auth['user'],
                'permissions' => array_values($permissions)
            )
        );

        $tokenrefresh = array(
            'iat' => $time,
            'exp' => $time + ($exp * $refreshMult),
            'data' => array(
                'type' => 'refresh',
                'name' => $auth['user'],
                'permissions' => array_values($permissions)
            )
        );

        $jwt = JWT::encode($token, $key);
        $jwtrefresh = JWT::encode($tokenrefresh, $key);

        header('Content-Type: application/json;charset=utf-8');
        // Legacy-compatible JSON object (same field names as original API).
        echo json_encode(array(
            'access_token' => $jwt,
            'expires_in' => $exp,
            'refresh_token' => $jwtrefresh,
            'token_type' => 'Bearer'
        ));
        die();
    }

    /**
     * Preferred renew endpoint (POST JSON or form body).
     */
    function renew($f3) {
        $input = json_decode($f3->get('BODY'), true);
        if (!is_array($input)) {
            $input = array();
        }
        $rnt = isset($input['refresh_token']) ? $input['refresh_token'] : $f3->get('POST.refresh_token');
        $access = isset($input['access_token']) ? $input['access_token'] : $f3->get('POST.access_token');
        $this->performRenew($f3, $rnt, $access);
    }

    /**
     * Shared renew implementation for POST and legacy GET.
     * Refresh token is required. Access token is optional (accepted for legacy clients).
     */
    protected function performRenew($f3, $rnt, $accessToken = null) {
        if (security::isAuthLocked($f3)) {
            security::logEvent('authentication_failure', array('reason' => 'rate_limited_renew'));
            header($_SERVER['SERVER_PROTOCOL'] . ' 429 Too Many Requests', true, 429);
            header('Content-Type: application/json;charset=utf-8');
            echo json_encode(array(
                'status' => 'fail',
                'errors' => array(array('status' => '429', 'detail' => 'Too many authentication attempts'))
            ));
            die();
        }

        if ($rnt === null || $rnt === '') {
            security::logEvent('authentication_failure', array('reason' => 'renew_missing_refresh_token'));
            header('Content-Type: application/json;charset=utf-8');
            echo json_encode(array('status' => 'unauthorized'));
            die();
        }

        $key = $f3->get('JWT_KEY');
        JWT::$leeway = security::JWT_LEEWAY_SECONDS;

        try {
            $refreshData = JWT::decode($rnt, $key, array('HS256'));
        } catch (Exception $e) {
            if ($e->getMessage() === 'Expired token') {
                security::logEvent('authentication_expired', array('reason' => 'refresh_token_expired'));
                header('Content-Type: application/json;charset=utf-8');
                echo json_encode(array('status' => 'expired', 'type' => 'refresh'));
                die();
            }
            security::logEvent('authentication_failure', array('reason' => 'invalid_refresh_token'));
            header('Content-Type: application/json;charset=utf-8');
            echo json_encode(array('status' => 'unauthorized'));
            die();
        }

        // Optional access_token accepted for legacy contract; signature checked within 60s leeway only.
        if ($accessToken !== null && $accessToken !== '') {
            try {
                JWT::decode($accessToken, $key, array('HS256'));
            } catch (Exception $e) {
                if ($e->getMessage() !== 'Expired token') {
                    // Expired access token is expected during renew; invalid signature is not.
                    security::logEvent('authentication_failure', array('reason' => 'invalid_access_token_for_renew'));
                    header('Content-Type: application/json;charset=utf-8');
                    echo json_encode(array('status' => 'unauthorized'));
                    die();
                }
                // Expired beyond leeway: still allow renew if refresh token is valid (legacy ERP).
            }
        }

        $time = time();
        $exp = intval($f3->get('JWT_EXPIRES'));
        $refreshMult = intval($f3->get('JWT_REFRESH_MULTIPLIER'));

        $claimData = isset($refreshData->data) ? $refreshData->data : new stdClass();
        if (is_object($claimData)) {
            $claimData = json_decode(json_encode($claimData), true);
        }
        if (!is_array($claimData)) {
            $claimData = array();
        }
        // New tokens mark refresh credentials explicitly. Legacy tokens without a type claim remain accepted.
        if (isset($claimData['type']) && (string)$claimData['type'] !== 'refresh') {
            security::logEvent('authentication_failure', array('reason' => 'renew_token_not_refresh'));
            header('Content-Type: application/json;charset=utf-8');
            echo json_encode(array('status' => 'unauthorized'));
            die();
        }
        unset($claimData['type']);
        $claimData['type'] = 'access';
        if (empty($claimData['permissions'])) {
            $defaults = $f3->get('API_DEFAULT_PERMISSIONS');
            $claimData['permissions'] = is_array($defaults) ? array_values($defaults) : array();
        }
        if (empty($claimData['name'])) {
            $claimData['name'] = (string)$f3->get('AMI_USER');
        }

        $token = array(
            'iat' => $time,
            'exp' => $time + $exp,
            'data' => $claimData
        );

        $tokenrefresh = array(
            'iat' => $time,
            'exp' => $time + ($exp * $refreshMult),
            'data' => array(
                'type' => 'refresh',
                'name' => isset($claimData['name']) ? $claimData['name'] : '',
                'permissions' => isset($claimData['permissions']) ? $claimData['permissions'] : array()
            )
        );

        $newJwt = JWT::encode($token, $key);
        $newRefresh = JWT::encode($tokenrefresh, $key);

        security::logEvent('authentication_success', array(
            'user' => security::auditUserLabel(isset($claimData['name']) ? (string)$claimData['name'] : '', $f3),
            'method' => 'refresh_token'
        ));

        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array(
            'access_token' => $newJwt,
            'expires_in' => $exp,
            'refresh_token' => $newRefresh,
            'token_type' => 'Bearer',
            'status' => 'authorized'
        ));
        die();
    }
}
