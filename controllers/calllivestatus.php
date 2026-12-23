<?php
/**
 * Live extension status via local AMI (call-report-api/live-status.php contract).
 *
 * GET /calllivestatus?extensions=100,101
 *
 * Auth: Bearer JWT with read and ami permissions, matching /extensions/statuses.
 * Uses the existing Issabel AMI account and ExtensionState (chan_sip and PJSIP).
 */
class calllivestatus extends rest {

    function __construct($f3) {
        parent::__construct($f3, 0, 0);
        security::requirePermission($f3, security::PERM_AMI);
        cdrreport::prepareResponse();
    }

    public function get($f3, $from_child = 0) {
        $extensionList = cdrreport::parseExtensions(cdrreport::req($f3, 'extensions', ''));
        if (!$extensionList) {
            cdrreport::fail(422, 'invalid_extensions', 'Extensions parameter is required.');
        }
        if (count($extensionList) > cdrreport::MAX_LIVE_EXTENSIONS) {
            cdrreport::fail(422, 'too_many_extensions', 'Too many extensions requested.');
        }

        $statuses = array();
        foreach ($extensionList as $extension) {
            $statuses[$extension] = array(
                'status' => 'unknown',
                'registered' => false,
                'in_call' => false,
            );
        }

        $ami = $this->amiConnection($f3);
        if (!$ami) {
            cdrreport::fail(503, 'ami_unavailable', 'Unable to retrieve PBX live status.', array(
                'extensions' => $statuses,
            ));
        }

        foreach ($extensionList as $extension) {
            $res = $ami->ExtensionState($extension, 'from-internal', 'cdr-live-' . $extension);
            if (!is_array($res) || !isset($res['Status'])) {
                continue;
            }
            $code = (int)$res['Status'];
            if ($code === 0) {
                $statuses[$extension] = array('status' => 'available', 'registered' => true, 'in_call' => false);
            } elseif (in_array($code, array(1, 2, 9, 16, 17), true)) {
                // In use, busy, in use + ringing, on hold, in use + on hold.
                $statuses[$extension] = array('status' => 'on_call', 'registered' => true, 'in_call' => true);
            } elseif ($code === 8) {
                $statuses[$extension] = array('status' => 'ringing', 'registered' => true, 'in_call' => false);
            } elseif (in_array($code, array(4, -1), true)) {
                $statuses[$extension] = array('status' => 'offline', 'registered' => false, 'in_call' => false);
            }
        }

        cdrreport::respond(array(
            'success' => true,
            'extensions' => $statuses,
            'source' => 'pbxapi_ami',
        ));
    }

    private function amiConnection($f3) {
        if ($f3->exists('AMI')) {
            return $f3->get('AMI');
        }
        $mgruser = $f3->get('MGRUSER');
        $mgrpass = $f3->get('MGRPASS');
        if ($mgruser === null || $mgruser === '' || $mgrpass === null || $mgrpass === '') {
            return null;
        }
        $errors = array();
        $ami = new asteriskmanager();
        if (!$ami->connect('localhost', $mgruser, $mgrpass, 'off', $errors) || !is_resource($ami->socket)) {
            return null;
        }
        stream_set_timeout($ami->socket, 5);
        $f3->set('AMI', $ami);
        return $ami;
    }
}
