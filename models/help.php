<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
*/

class help {

    function __construct($f3) {

        $this->db = $f3->get('DB');
        security::applyCors($f3);

        $localauth = new authorize();
        $localauth->authorized($f3);

        security::requirePermission($f3, security::PERM_ADMIN);
    }

    function display() {
        // Only list controllers that are explicitly routed (not filesystem scan).
        $results = array(
            'authenticate', 'extensions', 'trunks', 'outboundroutes', 'inboundroutes',
            'classofservice', 'ringgroups', 'queues', 'cdr', 'manager', 'blacklist',
            'callflow', 'timeconditions', 'timegroups', 'ivr', 'conferences',
            'recordings', 'musiconhold', 'systemrecordings', 'disa'
        );
        header('Content-Type: application/json;charset=utf-8');
        echo json_encode(array('controllers' => $results));
        die();
    }
}
