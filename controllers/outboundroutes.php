<?php

// completely customized by mesbah
 
class outboundroutes extends rest {
    protected $table           = "outbound_routes";
    protected $id_field        = 'route_id';
    protected $name_field      = 'name';
    protected $list_fields     = array('outcid','mohclass','dest','time_group_id');
    protected $extension_field = '';
    protected $has_callrecording = 1;
    protected $has_pinsets = 1;

    protected $field_map = array(
        'mohclass'           => 'music_on_hold_class',
        'outcid'             => 'outbound_callerid',
        'outcid_mode'        => 'outbound_callerid_mode',
        'match_cid'          => 'match_callerid',
        'seq'                => 'sequence',
        'dest'               => 'destination_if_congestion',
        'emergency_route'    => 'emergency_route',
        'intracompany_route' => 'intracompany_route',
        'password'           => 'password'
    );

    protected $transforms = array(
        'emergency_route'    => 'checked',
        'intracompany_route' => 'checked',
        'name' => 'no_spaces',
        'outbound_callerid_mode' => 'outcid'
    );

    protected $presentationTransforms = array(
        'emergency_route'        => 'presentation_checked',
        'intracompany_route'     => 'presentation_checked',
        'outbound_callerid_mode' => 'presentation_outcid'
    );

    protected $validations = array(
        'password'               => 'checkDigit',
        'outbound_callerid_mode' => array('override_extension',''),
        'call_recording'         => array('never','force','delayed',''),
    );

    protected $defaults = array(
        'outbound_callerid' => '',
        'music_on_hold_class' => 'default',
        'destination_if_congestion' => 'app-blackhole,hangup,1'
    );

    function __construct($f3, $ami_connect=0, $sql_mapper=1) {

        parent::__construct($f3,0,1);

        // Check to see if callrecording module is installed
        $query = "DESC callrecording_module";
        try {
            $this->db->exec($query);
        } catch(Exception $e) {
            $this->has_callrecording = 0;
        }

        // Check to see if pinset module is installed
        $query = "DESC pinset_usage";
        try {
            $this->db->exec($query);
        } catch(Exception $e) {
            $this->has_pinsets = 0;
        }
    }

    private function check_required_fields($f3,$input) {

        $errors = array();

        if(isset($input['trunks'])) {
            if(!is_array($input['trunks'])) {
                $errors[]=array('status'=>'422','source'=>'trunks','detail'=>'Must be an array');
                $this->dieWithErrors($errors);
            }

            $all_trunks = $this->get_trunks($f3);

            foreach($input['trunks'] as $idx=>$data) {
                if(!is_array($data)) {
                    $errors[]=array('status'=>'422','source'=>'trunks.'.$idx,'detail'=>'Must be an object');
                    continue;
                }
                if(!isset($data['trunk_id'])) {
                    $errors[]=array('status'=>'422','source'=>'trunks.trunk_id','detail'=>'Required field missing');
                } else {
                    $trunk_id = (string)$data['trunk_id'];
                    if(!in_array($trunk_id, $all_trunks, true)) {
                        $errors[]=array('status'=>'422','source'=>'trunks.trunk_id','detail'=>'Invalid trunk id');
                    }
                }
                if(!isset($data['sequence'])) {
                    $errors[]=array('status'=>'422','source'=>'trunks.sequence','detail'=>'Required field missing');
                }
            }
            if(count($errors)>0) {
                $this->dieWithErrors($errors);
            }
        }

        // Align with native FreePBX/Issabel outbound dial patterns (Core::updatePatterns):
        // allow 0-9, *, #, +, -, ., [], and X/Z/N for all four pattern columns.
        if(isset($input['patterns'])) {
            if(!is_array($input['patterns'])) {
                $errors[]=array('status'=>'422','source'=>'patterns','detail'=>'Must be an array');
                $this->dieWithErrors($errors);
            }
            if(count($input['patterns'])>0) {
                $pattern_filter = '/[^0-9\*\#\+\-\.\[\]xXnNzZ]/';
                $fields = array(
                    'match_pattern_prefix',
                    'match_pattern_pass',
                    'match_callerid',
                    'prepend_digits'
                );
                foreach($input['patterns'] as $idx=>$element) {
                    if(!is_array($element)) {
                        $errors[]=array('status'=>'422','source'=>'patterns.'.$idx,'detail'=>'Must be an object');
                        continue;
                    }
                    foreach($fields as $field) {
                        if(isset($input['patterns'][$idx][$field])) {
                            $value = (string)$input['patterns'][$idx][$field];
                            $cleaned = preg_replace($pattern_filter, '', $value);
                            if($value !== $cleaned) {
                                $errors[]=array(
                                    'status'=>'422',
                                    'source'=>'patterns.'.$field,
                                    'detail'=>'Incorrect format. Allowed: digits, X/Z/N, ., +, *, #, - and []'
                                );
                            }
                        }
                    }
                }
            }
        }
        if(count($errors)>0) {
            $this->dieWithErrors($errors);
        }
    }

    private function get_trunks($f3) {
        $db = $f3->get('DB');
        $query = "SELECT trunkid FROM trunks";
        $rows = $db->exec($query);
        $all_trunks_ids = array();
        if(is_array($rows)) {
            foreach($rows as $idx=>$data) {
               $all_trunks_ids[]=(string)$data['trunkid'];
            }
        }
        return $all_trunks_ids;
    }

    /**
     * Attach route sequence from outbound_route_sequence.
     */
    private function attach_sequence($db, &$original_results) {
        foreach($original_results as $idx=>$mainrow) {
            $query = "SELECT seq FROM outbound_route_sequence WHERE route_id=?";
            $rows = $db->exec($query,array($mainrow['id']));
            if(is_array($rows) && count($rows)>0) {
                $original_results[$idx]['sequence']=(string)$rows[0]['seq'];
            } else {
                $original_results[$idx]['sequence']='';
            }
        }
    }

    public function get($f3, $from_child=0) {

        $db = $f3->get('DB');

        $original_results = parent::get($f3,1);
        if(!is_array($original_results)) {
            $original_results = array();
        }

        // Look for patterns
        foreach($original_results as $idx=>$mainrow) {
            $query = "SELECT * FROM outbound_route_patterns WHERE route_id=?";
            $rows = $db->exec($query,array($mainrow['id']));
            if(!is_array($rows)) { $rows = array(); }
            foreach($rows as $idx2=>$data) {
                foreach($data as $key=>$val) {
                    $finalkey = isset($this->field_map[$key])?$this->field_map[$key]:$key;
                    unset($rows[$idx2][$key]);
                    $rows[$idx2][$finalkey]=$val;
                }
                unset($rows[$idx2]['route_id']);
            }
            $original_results[$idx]['patterns']=count($rows)>0?$rows:array();
        }

        // Look for trunks
        foreach($original_results as $idx=>$mainrow) {
            $query = "SELECT * FROM outbound_route_trunks WHERE route_id=? ORDER BY seq";
            $rows = $db->exec($query,array($mainrow['id']));
            if(!is_array($rows)) { $rows = array(); }
            foreach($rows as $idx2=>$data) {
                foreach($data as $key=>$val) {
                    $finalkey = isset($this->field_map[$key])?$this->field_map[$key]:$key;
                    unset($rows[$idx2][$key]);
                    $rows[$idx2][$finalkey]=$val;
                }
                unset($rows[$idx2]['route_id']);
            }
            $original_results[$idx]['trunks']=count($rows)>0?$rows:array();
        }

        $this->attach_sequence($db, $original_results);

        // Call Recording
        if($this->has_callrecording==1) {
            foreach($original_results as $idx=>$mainrow) {
                $query = "SELECT callrecording FROM callrecording_module WHERE extension=? AND display='routing'";
                $rows = $db->exec($query,array($mainrow['id']));
                if(is_array($rows) && count($rows)>0) {
                    $original_results[$idx]['call_recording']=$rows[0]['callrecording'];
                } else {
                    $original_results[$idx]['call_recording']='';
                }
            }
        }

        // Pinsets
        if($this->has_pinsets==1) {
            foreach($original_results as $idx=>$mainrow) {
                $query = "SELECT pinsets_id FROM pinset_usage WHERE foreign_id=? AND dispname='routing'";
                $rows = $db->exec($query,array($mainrow['id']));
                if(is_array($rows) && count($rows)>0) {
                    $original_results[$idx]['pinsets_id']=$rows[0]['pinsets_id'];
                } else {
                    $original_results[$idx]['pinsets_id']='0';
                }
            }
        }

        $this->outputSuccess($original_results);
    }

    public function delete($f3,$from_child) {

        $errors = array();
        $db = $f3->get('DB');

        // DELETE may arrive with Content-Type: application/json and an empty body.
        // parseInputData must tolerate that; still normalize to an array for applyChanges.
        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }
        if(!array_key_exists('reload', $input)) {
            $input['reload'] = true;
        }

        $allids = $f3->get('PARAMS.id');
        if($allids==='' || $allids===null) {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }

        $arrids  = preg_split("/,/",$allids);
        $clean_ids = array();
        foreach($arrids as $oneid) {
            $oneid = trim((string)$oneid);
            if($oneid==='') {
                continue;
            }
            $clean_ids[] = $oneid;

            // Block delete when Class of Service includes this outbound route context.
            try {
                $refs = $db->exec(
                    "SELECT context FROM customcontexts_includes WHERE include=? LIMIT 1",
                    array('outrt-'.$oneid)
                );
                if(is_array($refs) && count($refs)>0) {
                    $errors[]=array(
                        'status'=>'409',
                        'source'=>'id',
                        'detail'=>'Outbound route is referenced by a Class of Service and cannot be deleted'
                    );
                    $this->dieWithErrors($errors);
                }
            } catch(\PDOException $e) {
                // customcontexts module may be absent
            }
        }

        if(count($clean_ids)===0) {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }

        parent::delete($f3,1);

        $cuantos = count($clean_ids);
        $repl    = str_repeat('?,',$cuantos);
        $repl    = substr($repl,0,-1);

        $query = "DELETE FROM outbound_route_patterns WHERE route_id IN ($repl)";
        try {
            $db->exec($query,$clean_ids);
        } catch(\PDOException $e) {
            error_log('PBX outbound route pattern cleanup failure: SQLSTATE '.$e->getCode());
            $errors[]=array('status'=>'500','detail'=>'Outbound route cleanup failed');
            $this->dieWithErrors($errors);
        }

        $query = "DELETE FROM outbound_route_trunks WHERE route_id IN ($repl)";
        try {
            $db->exec($query,$clean_ids);
        } catch(\PDOException $e) {
            error_log('PBX outbound route trunk cleanup failure: SQLSTATE '.$e->getCode());
            $errors[]=array('status'=>'500','detail'=>'Outbound route cleanup failed');
            $this->dieWithErrors($errors);
        }

        $query = "DELETE FROM outbound_route_sequence WHERE route_id IN ($repl)";
        try {
            $db->exec($query,$clean_ids);
        } catch(\PDOException $e) {
            error_log('PBX outbound route sequence cleanup failure: SQLSTATE '.$e->getCode());
            $errors[]=array('status'=>'500','detail'=>'Outbound route cleanup failed');
            $this->dieWithErrors($errors);
        }

        if($this->has_callrecording==1) {
            try {
                $db->exec("DELETE FROM callrecording_module WHERE display='routing' AND extension IN ($repl)", $clean_ids);
            } catch(\PDOException $e) {
                error_log('PBX outbound route callrecording cleanup failure: SQLSTATE '.$e->getCode());
            }
        }

        if($this->has_pinsets==1) {
            try {
                $db->exec("DELETE FROM pinset_usage WHERE dispname='routing' AND foreign_id IN ($repl)", $clean_ids);
            } catch(\PDOException $e) {
                error_log('PBX outbound route pinset cleanup failure: SQLSTATE '.$e->getCode());
            }
        }

        $this->applyChanges($input);
    }

    /**
     * Nested / related payload keys are not columns on outbound_routes.
     * Strip them before the parent SQL mapper runs.
     */
    private function strip_related_fields($input) {
        if(!is_array($input)) {
            return array();
        }
        unset(
            $input['patterns'],
            $input['trunks'],
            $input['pinsets_id'],
            $input['call_recording'],
            $input['sequence'],
            $input['reload'],
            $input['route_id'],
            $input['id']
        );
        return $input;
    }

    private function prepare_parent_body($f3, $input) {
        $main = $this->strip_related_fields($input);
        $f3->set('BODY', json_encode($main));
        $f3->set('SERVER.CONTENT_TYPE', 'application/json');
    }

    public function put($f3,$from_child) {

        $errors = array();

        $route_id = $f3->get('PARAMS.id');
        if($route_id==='' || $route_id===null) {
            $errors[]=array('status'=>'405','detail'=>'Unable to update. Missing record id');
            $this->dieWithErrors($errors);
        }

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $this->check_required_fields($f3,$input);

        // Omitted patterns/trunks are left unchanged (preserve existing route configuration).
        $this->prepare_parent_body($f3, $input);
        parent::put($f3,1);

        if(array_key_exists('patterns', $input)) {
            $this->insert_patterns($f3,$input,$route_id);
        }

        if(array_key_exists('trunks', $input)) {
            $this->insert_trunks($f3,$input,$route_id);
        }

        if(array_key_exists('pinsets_id', $input)) {
            $this->set_pinsets($f3,$input,$route_id);
        }

        if(array_key_exists('call_recording', $input)) {
            $this->set_callrecording($f3,$input,$route_id);
        }

        if(array_key_exists('sequence', $input) && $input['sequence']!=='' && $input['sequence']!==null) {
            $this->set_sequence($f3,$route_id,$input['sequence']);
        }

        $this->applyChanges($input);
    }

    public function post($f3, $from_child=0) {

        $db = $f3->get('DB');
        $errors = array();

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $this->check_required_fields($f3,$input);

        $forced_id = 0;
        if(isset($input['route_id'])) {
            $forced_id = intval($input['route_id']);
        } elseif(isset($input['id'])) {
            $forced_id = intval($input['id']);
        }

        if($forced_id > 0) {
            $existing = $db->exec("SELECT route_id FROM outbound_routes WHERE route_id=?", array($forced_id));
            if(is_array($existing) && count($existing) > 0) {
                $errors[]=array('status'=>'409','source'=>'route_id','detail'=>'Outbound route id already exists');
                $this->dieWithErrors($errors);
            }
        }

        // Parent mapper only receives outbound_routes columns; keep nested payload in $input.
        $main = $this->strip_related_fields($input);
        if($forced_id > 0) {
            $main['route_id'] = (string)$forced_id;
        }
        $f3->set('BODY', json_encode($main));
        $f3->set('SERVER.CONTENT_TYPE', 'application/json');

        $route_id = parent::post($f3,1);

        if(array_key_exists('patterns', $input)) {
            $this->insert_patterns($f3,$input,$route_id);
        }

        if(array_key_exists('trunks', $input)) {
            $this->insert_trunks($f3,$input,$route_id);
        }

        if(array_key_exists('pinsets_id', $input)) {
            $this->set_pinsets($f3,$input,$route_id);
        }

        if(array_key_exists('call_recording', $input)) {
            $this->set_callrecording($f3,$input,$route_id);
        }

        if(array_key_exists('sequence', $input) && $input['sequence']!=='' && $input['sequence']!==null) {
            $this->set_sequence($f3,$route_id,$input['sequence']);
        } else {
            $this->insert_sequence($f3,$route_id);
        }

        $this->applyChanges($input);

        $loc = $f3->get('REALM');
        header("Location: $loc/$route_id", true, 201);
        header('Content-Type: application/json;charset=utf-8');
        $final = array(
            'status' => 'success',
            'results' => array(
                array(
                    'id' => (string)$route_id,
                    'name' => isset($input['name']) ? (string)$input['name'] : '',
                )
            )
        );
        echo json_encode($final);
        die();
    }

    private function set_pinsets($f3,$input,$route_id) {

        if($this->has_pinsets==0) { return; }

        $db = $f3->get('DB');

        $query = "DELETE FROM pinset_usage WHERE foreign_id=? AND dispname='routing'";
        $db->exec($query,array($route_id));

        if(intval($input['pinsets_id'])>0) {
            $query = "INSERT INTO pinset_usage (pinsets_id,dispname,foreign_id) VALUES (?,'routing',?)";
            $db->exec($query,array($input['pinsets_id'],$route_id));
        }
    }

    private function set_callrecording($f3,$input,$route_id) {

        if($this->has_callrecording==0) { return; }

        $db = $f3->get('DB');

        $query = "DELETE FROM callrecording_module WHERE extension=? AND display='routing'";
        $db->exec($query,array($route_id));

        if(isset($input['call_recording']) && $input['call_recording']<>'') {
            $query = "INSERT INTO callrecording_module (extension,callrecording,display) VALUES (?,?,'routing')";
            $db->exec($query,array($route_id,$input['call_recording']));
        }
    }

    private function insert_sequence($f3,$route_id) {
        $db = $f3->get('DB');
        $query = "SELECT max(seq) AS seq FROM outbound_route_sequence";
        $row = $db->exec($query);

        $lastseq = (is_array($row) && isset($row[0]['seq'])) ? $row[0]['seq'] : '';

        if($lastseq=='' || $lastseq===null) {
            $lastseq=0;
        } else {
             $lastseq = intval($lastseq);
             $lastseq = $lastseq+1;
        }

        $query = "INSERT INTO outbound_route_sequence (route_id, seq) VALUES (?,?)";
        $db->exec($query,array($route_id,$lastseq));
    }

    private function set_sequence($f3,$route_id,$sequence) {
        $db = $f3->get('DB');
        $seq = intval($sequence);

        $existing = $db->exec("SELECT route_id FROM outbound_route_sequence WHERE route_id=?", array($route_id));
        if(is_array($existing) && count($existing)>0) {
            $db->exec("UPDATE outbound_route_sequence SET seq=? WHERE route_id=?", array($seq, $route_id));
        } else {
            $db->exec("INSERT INTO outbound_route_sequence (route_id, seq) VALUES (?,?)", array($route_id, $seq));
        }
    }

    private function insert_patterns($f3,$input,$route_id) {

        $db = $f3->get('DB');

        $defaults = array (
           'match_pattern_prefix' => '',
           'match_pattern_pass' => '',
           'match_cid' => '',
           'prepend_digits' => ''
        );

        $query = "DELETE FROM outbound_route_patterns WHERE route_id=?";
        $db->exec($query,array($route_id));

        if(!isset($input['patterns']) || !is_array($input['patterns']) || count($input['patterns'])===0) {
            return;
        }

        foreach($input['patterns'] as $idx=>$data) {
            if(!is_array($data)) {
                continue;
            }

            $fields = array();
            $vals   = array();
            $marks  = array();

            $fields[] = 'route_id';
            $vals[]   = $route_id;
            $marks[]  = '?';
            foreach($defaults as $key=>$val) {
                $final_key = isset($this->field_map[$key])?$this->field_map[$key]:$key;
                $final_val = isset($data[$final_key])?$data[$final_key]:$val;
                $fields[]=$key;
                $marks[]='?';
                $vals[]=$final_val;
            }
            $query = "INSERT INTO outbound_route_patterns (`".implode("`,`",$fields)."`) VALUES (".implode(",",$marks).")";
            $db->exec($query,$vals);
        }
    }

    private function insert_trunks($f3,$input,$route_id) {

        $db   = $f3->get('DB');

        $defaults = array (
           'trunk_id' => '1',
           'seq' => '0'
        );

        $query = "DELETE FROM outbound_route_trunks WHERE route_id=?";
        $db->exec($query,array($route_id));

        if(!isset($input['trunks']) || !is_array($input['trunks']) || count($input['trunks'])===0) {
            return;
        }

        foreach($input['trunks'] as $idx=>$data) {
            if(!is_array($data)) {
                continue;
            }

            $fields = array();
            $vals   = array();
            $marks  = array();

            $fields[] = 'route_id';
            $vals[]   = $route_id;
            $marks[]  = '?';
            foreach($defaults as $key=>$val) {
                $final_key = isset($this->field_map[$key])?$this->field_map[$key]:$key;
                $final_val = isset($data[$final_key])?$data[$final_key]:$val;
                $fields[]=$key;
                $marks[]='?';
                $vals[]=$final_val;
            }
            $query = "INSERT INTO outbound_route_trunks (`".implode("`,`",$fields)."`) VALUES (".implode(",",$marks).")";
            $db->exec($query,$vals);
        }
    }

    public function checked($data) {
        if($data==1 || $data=="1" || $data==strtolower("on") || $data=='yes' || $data=='YES') { return 'YES'; } else { return ''; }
    }

    public function presentation_checked($data) {
        if($data==='YES' || $data==='yes' || $data==='on' || $data==='1' || $data===1) { return 'yes'; } else { return 'no'; }
    }

    protected function checkDigit($data,$field,&$errors) {
        if(!preg_match("/^([0-9]*)$/",$data)) {
            $errors[]=array('status'=>'422','source'=>$field,'detail'=>'Only digits allowed');
        }
        return $data;
    }

    public function no_spaces($data) {
        return preg_replace("/[^A-Za-z0-9_-]/", "", $data);
    }

    public function outcid($data) {
        if($data=='no' || $data==='' || $data===null) { return ''; } else { return 'override_extension'; }
    }

    public function presentation_outcid($data) {
        if($data=='') { return 'no'; } else { return 'yes'; }
    }

}
