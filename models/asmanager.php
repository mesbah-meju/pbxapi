<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2018 Issabel Foundation                                |
  +----------------------------------------------------------------------+
*/

class asmanager {
    protected $conn;
    protected $ami;

    function __construct($f3) {

        security::applyCors($f3);

        $localauth = new authorize();
        $localauth->authorized($f3);

        security::requirePermission($f3, security::PERM_AMI);

        $mgruser = $f3->get('MGRUSER');
        $mgrpass = $f3->get('MGRPASS');
        $errors = array();
        $this->ami  = new asteriskmanager();
        $this->conn = $this->ami->connect('localhost', $mgruser, $mgrpass, 'off', $errors);
        if(!$this->conn) {
           header('Content-Type: application/json;charset=utf-8');
           echo json_encode(array('status'=>'error','reason'=>'Could not connect to AMI'));
           die();
        }
    }

}
