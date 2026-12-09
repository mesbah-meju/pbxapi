<?php

// completely customized by mesbah

class classofservice extends rest {
    protected $table      = "customcontexts_contexts";
    protected $id_field   = 'context';
    // API "name" carries the context identifier (ERP sends name=<context>).
    protected $name_field = 'context';
    protected $extension_field = '';
    protected $list_fields  = array('context','description');

    protected $provides_destinations = true;
    protected $category              = 'Class of Service';

    public function getDestinations($f3) {
        $ret = array();
        if($this->provides_destinations == true) {
            $res = $this->get($f3,1);
            $entity = ($this->category<>'')?$this->category:get_class($this);
            $ret[$entity][]=array('name'=>'Full Internal Access', 'destination'=>'from-internal,${EXTEN},1');
            foreach($res as $key=>$val) {
                $ext = ($this->extension_field<>'')?$val[$this->extension_field]:'s';
                $ret[$entity][]=array('name'=>$val['name'], 'destination'=>$val['name'].',${EXTEN},1');
            }
        }
        return $ret;
    }

    protected $field_map =  array(
      'dialrules'              => 'dial_rules',
      'faildestination'        => 'destination.failover',
      'featurefaildestination' => 'destination.feature_code_failover',
      'failpin'                => 'destination.failover_pin',
      'featurefailpin'         => 'destination.feature_code_pin',
      'failpincdr'             => 'destination.fail_pin_cdr',
      'featurefailpincdr'      => 'destination.feature_code_fail_pin_cdr'
    );

    private function strip_related_fields($input) {
        if(!is_array($input)) {
            return array();
        }
        unset($input['contexts'], $input['reload']);
        return $input;
    }

    /**
     * Native failpincdr / featurefailpincdr are integers. Empty strings from JSON
     * clients break strict MySQL inserts/updates via the SQL mapper.
     */
    private function normalize_integer_destination_fields($input) {
        if(!is_array($input)) {
            return array();
        }

        $intKeys = array(
            'destination.fail_pin_cdr',
            'destination.feature_code_fail_pin_cdr',
            'failpincdr',
            'featurefailpincdr'
        );

        if(isset($input['destination']) && is_array($input['destination'])) {
            foreach(array('fail_pin_cdr', 'feature_code_fail_pin_cdr') as $key) {
                if(array_key_exists($key, $input['destination'])) {
                    $input['destination'][$key] = $this->normalize_flag_int($input['destination'][$key]);
                }
            }
        }

        foreach($intKeys as $key) {
            if(array_key_exists($key, $input)) {
                $input[$key] = $this->normalize_flag_int($input[$key]);
            }
        }

        return $input;
    }

    private function normalize_flag_int($value) {
        if($value === null || $value === '') {
            return 0;
        }
        if(is_bool($value)) {
            return $value ? 1 : 0;
        }
        $value = trim((string)$value);
        if($value === '' || $value === 'off' || $value === 'no' || $value === 'false') {
            return 0;
        }
        if($value === 'on' || $value === 'yes' || $value === 'true') {
            return 1;
        }
        return (preg_match('/^-?\d+$/', $value)) ? (int)$value : 0;
    }

    private function normalize_timegroup_id($value) {
        if($value === null || $value === '') {
            return null;
        }
        if(is_numeric($value)) {
            return (int)$value;
        }
        $value = trim((string)$value);
        if($value === '' || !preg_match('/^-?\d+$/', $value)) {
            return null;
        }
        return (int)$value;
    }

    private function prepare_parent_body($f3, $input) {
        $main = $this->strip_related_fields($input);
        $main = $this->normalize_integer_destination_fields($main);
        $f3->set('BODY', json_encode($main));
        $f3->set('SERVER.CONTENT_TYPE', 'application/json');
    }

    private function check_contexts($input) {
        $errors = array();
        if(!array_key_exists('contexts', $input)) {
            return;
        }
        if(!is_array($input['contexts'])) {
            $errors[]=array('status'=>'422','source'=>'contexts','detail'=>'Must be an array');
            $this->dieWithErrors($errors);
        }
        foreach($input['contexts'] as $idx=>$data) {
            if(!is_array($data)) {
                $errors[]=array('status'=>'422','source'=>'contexts.'.$idx,'detail'=>'Must be an object');
                continue;
            }
            if(!isset($data['include']) || trim((string)$data['include'])==='') {
                $errors[]=array('status'=>'422','source'=>'contexts.include','detail'=>'Required field missing');
            }
            if(!isset($data['sort']) && !isset($data['sequence'])) {
                $errors[]=array('status'=>'422','source'=>'contexts.sort','detail'=>'Required field missing');
            }
        }
        if(count($errors)>0) {
            $this->dieWithErrors($errors);
        }
    }

    private function insert_contexts($f3, $input, $cosid) {
        $db = $f3->get('DB');
        $errors = array();

        $query = "DELETE FROM customcontexts_includes WHERE context=?";
        $db->exec($query, array($cosid));

        if(!isset($input['contexts']) || !is_array($input['contexts'])) {
            return;
        }

        $already = array();
        foreach($input['contexts'] as $data) {
            if(!is_array($data) || !isset($data['include'])) {
                continue;
            }
            $include = trim((string)$data['include']);
            if($include==='' || in_array($include, $already, true)) {
                continue;
            }
            $timegroup = array_key_exists('timegroup_id', $data)
                ? $data['timegroup_id']
                : (array_key_exists('timegroupid', $data) ? $data['timegroupid'] : null);
            $timegroup = $this->normalize_timegroup_id($timegroup);

            $userules = array_key_exists('use_rules', $data)
                ? $data['use_rules']
                : (array_key_exists('userules', $data) ? $data['userules'] : null);
            if($userules === '') {
                $userules = null;
            }

            $sort = isset($data['sort']) ? $data['sort'] : (isset($data['sequence']) ? $data['sequence'] : 0);
            if(!is_numeric($sort)) {
                $sort = 0;
            }
            $sort = (int)$sort;

            try {
                $db->exec(
                    "INSERT INTO customcontexts_includes (context,include,timegroupid,userules,sort) VALUES (?,?,?,?,?)",
                    array($cosid, $include, $timegroup, $userules, $sort)
                );
                $already[] = $include;
            } catch(\PDOException $e) {
                error_log('PBX class of service include failure: SQLSTATE '.$e->getCode());
                $errors[]=array(
                    'status'=>'422',
                    'source'=>'contexts',
                    'detail'=>'Class of service include could not be saved. Check include names and time group values.'
                );
                $this->dieWithErrors($errors);
            }
        }
    }

    public function get($f3, $from_child=0) {

        $db  = $f3->get('DB');
        $errors = array();

        $paramid = $f3->get('PARAMS.id');

        if($paramid==='list') {
            try {
                $rows = $db->exec(
                    "SELECT a.*,b.description AS category
                     FROM customcontexts_includes_list a
                     LEFT JOIN customcontexts_contexts_list b ON a.context=b.context
                     ORDER BY b.description,a.include"
                );
            } catch(\PDOException $e) {
                error_log('PBX class of service includes list failure: SQLSTATE '.$e->getCode());
                $errors[]=array(
                    'status'=>'500',
                    'detail'=>'Unable to load available Class of Service includes'
                );
                $this->dieWithErrors($errors);
            }
            if(!is_array($rows)) {
                $rows = array();
            }
            $this->outputSuccess($rows);
        }

        $rows = parent::get($f3,1);
        if(!is_array($rows)) {
            $rows = array();
        }

        foreach($rows as $idx=>$data) {
            $contexts=array();
            $contextId = isset($data['id']) ? $data['id'] : (isset($data['name']) ? $data['name'] : '');
            if($contextId === '' || $contextId === null) {
                $rows[$idx]['contexts'] = array();
                continue;
            }
            try {
                $rews = $db->exec(
                    "SELECT include,timegroupid AS timegroup_id,userules as use_rules,sort
                     FROM customcontexts_includes
                     WHERE context=?
                     ORDER BY sort",
                    array($contextId)
                );
                if(is_array($rews)) {
                    foreach($rews as $idx2=>$data2) {
                        if(!is_array($data2)) {
                            continue;
                        }
                        // Normalize nulls for JSON clients.
                        if(!isset($data2['timegroup_id']) || $data2['timegroup_id']===null) {
                            $data2['timegroup_id'] = '';
                        }
                        if(!isset($data2['use_rules']) || $data2['use_rules']===null) {
                            $data2['use_rules'] = '';
                        }
                        $contexts[]=$data2;
                    }
                }
            } catch(\PDOException $e) {
                error_log('PBX class of service includes read failure: SQLSTATE '.$e->getCode());
                $errors[]=array(
                    'status'=>'500',
                    'detail'=>'Unable to load Class of Service includes'
                );
                $this->dieWithErrors($errors);
            }
            $rows[$idx]['contexts']=$contexts;
        }

        if(is_array($from_child)) {
            $this->outputSuccess($rows);
        } else {
            return $rows;
        }
    }

    public function put($f3,$from_child) {

        $db  = $f3->get('DB');
        $errors = array();

        $cosid = $f3->get('PARAMS.id');
        if($cosid==='' || $cosid===null) {
            $errors[]=array('status'=>'405','detail'=>'Unable to update. Missing record id');
            $this->dieWithErrors($errors);
        }

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $this->check_contexts($input);

        // Omitted contexts keep existing includes.
        $this->prepare_parent_body($f3, $input);
        parent::put($f3,1);

        if(array_key_exists('contexts', $input)) {
            $this->insert_contexts($f3, $input, $cosid);
        }

        $this->applyChanges($input);
    }

    public function post($f3, $from_child=0) {

        $db  = $f3->get('DB');
        $errors = array();

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $this->check_contexts($input);

        // description is UNIQUE on customcontexts_contexts — empty string collides across rows.
        if(!isset($input['description']) || trim((string)$input['description'])==='') {
            $fallback = '';
            if(isset($input['name']) && trim((string)$input['name'])!=='') {
                $fallback = trim((string)$input['name']);
            }
            $input['description'] = $fallback;
        }

        $this->prepare_parent_body($f3, $input);
        $cosid = parent::post($f3,1);

        if(array_key_exists('contexts', $input)) {
            $this->insert_contexts($f3, $input, $cosid);
        }

        $this->applyChanges($input);

        $loc = $f3->get('REALM');
        header("Location: $loc/".rawurlencode((string)$cosid), true, 201);
        header('Content-Type: application/json;charset=utf-8');
        $final = array(
            'status' => 'success',
            'results' => array(
                array(
                    'id' => (string)$cosid,
                    'name' => (string)$cosid,
                    'description' => isset($input['description']) ? (string)$input['description'] : '',
                )
            )
        );
        echo json_encode($final);
        die();
    }

    public function delete($f3,$from_child) {

        $db = $f3->get('DB');
        $errors = array();

        // DELETE may arrive with Content-Type: application/json and an empty body.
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

        $arrids = preg_split("/,/",$allids);
        foreach($arrids as $oneid) {
            $oneid = trim((string)$oneid);
            if($oneid==='') {
                continue;
            }

            // Block delete when devices still use this context.
            // Issabel stores both chan_sip and PJSIP endpoint context in `sip`
            // (extensions.php maps tech pjsip → sip keyword table). Also check iax/dahdi.
            $device_tables = array('sip', 'iax', 'dahdi');
            foreach($device_tables as $tech_table) {
                try {
                    $refs = $db->exec(
                        "SELECT id FROM ".$tech_table." WHERE keyword='context' AND data=? LIMIT 1",
                        array($oneid)
                    );
                    if(is_array($refs) && count($refs)>0) {
                        $errors[]=array(
                            'status'=>'409',
                            'source'=>'id',
                            'detail'=>'Class of Service is assigned to one or more devices and cannot be deleted'
                        );
                        $this->dieWithErrors($errors);
                    }
                } catch(\PDOException $e) {
                    // technology table may be absent on some installs
                }
            }
        }

        parent::delete($f3,1);

        foreach($arrids as $oneid) {
            $oneid = trim((string)$oneid);
            if($oneid==='') {
                continue;
            }
            try {
                $db->exec("DELETE FROM customcontexts_includes WHERE context=?", array($oneid));
            } catch(\PDOException $e) {
                error_log('PBX class of service include cleanup failure: SQLSTATE '.$e->getCode());
                $errors[]=array('status'=>'500','detail'=>'Class of service cleanup failed');
                $this->dieWithErrors($errors);
            }
        }

        $this->applyChanges($input);
    }

}
