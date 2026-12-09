<?php

class inboundroutes extends rest {
    protected $table      = "incoming";
    protected $id_field   = 'extension';
    protected $name_field = 'description';
    protected $extension_field = 'extension';
    protected $list_fields = array('description','extension','destination','cidnum');
    protected $search_field    = 'description,extension';
    protected $has_callrecording = 1;
    protected $has_cidlookup = 1;
    protected $has_fax = 1;
    protected $has_language = 1;
    protected $valid_cid_lookups = array('0');

    // incoming table does not have a primary key, routes are identified by both extension and cidnum fields
    // so we have to make special conditions for loading data and use a special id using ^ as a separator
    // so the id field will be extension^cidnum
 
    protected $special_unique_condition = 'extension,cidnum';

    protected $sql_preparation_queries = array(
        'ALTER TABLE incoming ADD PRIMARY KEY (extension,cidnum)'
    );

    protected $field_map = array(
        'cidnum'        => 'callerid_number',
        'mohclass'      => 'music_on_hold_class',
        'destination'   => 'destination',
        'pricid'        => 'cid_priority_route',
        'alertinfo'     => 'alert_info',
        'grppre'        => 'cid_name_prefix',
        'ringing'       => 'signal_ringing',
        'delay_answer'  => 'pause_before_answer',
        'privacyman'    => 'privacy_manager.enabled',
        'pmmaxretries'  => 'privacy_manager.max_attempts',
        'pmminlength'   => 'privacy_manager.min_length',
        'language'      => 'language',
        'fax_detect.detection'     => 'fax_detect.detection_type',
        'fax_detect.detectionwait' => 'fax_detect.detection_time',
        'fax_detect.destination'   => 'fax_detect.destination'
    );

    protected $validations = array(
        'call_recording'          => array('never','force','delayed',''),
        'privacy_manager.enabled' => array('1','0'),
        'callerid_lookup'         => 'check_cidlookup'
    );

    protected $transforms = array(
        'privacy_manager.enabled'    => 'transformPrivacy',
        'cid_priority_route'         => 'checked',
    );

    protected $presentationTransforms = array(
        'privacy_manager.enabled'    => 'presentationTransformPrivacy',
        'cid_priority_route'         => 'presentation_checked',
    );

    protected function presentationTransformPrivacy($data) {
        if($data=='1') { return 'yes'; } else { return 'no'; }
    }
    protected function transformPrivacy($data) {
        if($data=='yes') { return '1'; } else { return '0'; }
    }

    function __construct($f3, $ami_connect=0, $sql_mapper=1) {

        parent::__construct($f3,0,1);

        // Check to see if callrecording module is installed
        $query = "DESC callrecording_module"; 
        try {
            $this->db->exec($query);
        } catch(Exception $e) {
            $this->has_callrecording = 0;
        }

        // Check to see if cid lookup module is installed
        $query = "DESC cidlookup_incoming"; 
        try {
            $this->db->exec($query);
            $query = "SELECT cidlookup_id FROM cidlookup";
            $rows = $this->db->exec($query);
            foreach($rows as $row) {
                $this->valid_cid_lookups[]=$row['cidlookup_id'];
            }
        } catch(Exception $e) {
            $this->has_cidlookup = 0;
        }

        // Optional modules: detect once via information_schema (do not catch-all SQL errors)
        $this->has_fax = $this->optionalTableExists('fax_incoming') ? 1 : 0;
        $this->has_language = $this->optionalTableExists('language_incoming') ? 1 : 0;

        // Parent uses DESC to probe the primary table; on some MariaDB/PDO builds a prepared
        // DESCRIBE can fail and leave $this->data null while incoming still exists. Recover so
        // composite-ID PUT (e.g. 09617060097^) can load/update destinations.
        $this->ensureIncomingMapper();
    }

    /**
     * True when table exists in the current database.
     */
    private function optionalTableExists($table_name) {
        $query = "SELECT 1 FROM information_schema.TABLES"
               . " WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? LIMIT 1";
        $rows = $this->db->exec($query, array($table_name));
        return is_array($rows) && count($rows) > 0;
    }

    /**
     * Ensure Fat-Free SQL mapper is available when the incoming table exists.
     */
    private function ensureIncomingMapper() {
        if(is_object($this->data)) {
            return;
        }
        if(!$this->optionalTableExists($this->table)) {
            $this->module_installed = false;
            return;
        }

        $this->module_installed = true;

        if(isset($this->sql_preparation_queries) && is_array($this->sql_preparation_queries)) {
            foreach($this->sql_preparation_queries as $query) {
                try {
                    $this->db->exec($query);
                } catch(Exception $e) {
                    // Ignore — PK may already exist.
                }
            }
        }

        try {
            $this->data = new DB\SQL\Mapper($this->db, $this->table);
        } catch(Exception $e) {
            $this->module_installed = false;
            $this->data = null;
            return;
        }

        if($this->extension_field<>'') {
            $this->field_map[$this->extension_field]='extension';
        }
        if($this->name_field<>'') {
            $this->field_map[$this->name_field]='name';
        }
    }

    public function get($f3, $from_child=0) {

        $db = $f3->get('DB');

        $original_results = parent::get($f3,1);
        if(!is_array($original_results)) {
            $original_results = array();
        }

        // Look for fax (optional module — missing table must not abort discovery)
        foreach($original_results as $idx=>$mainrow) {
            list($extension,$cidnum) = $this->routeKeysFromRow($mainrow);
            if($this->has_fax==1) {
                $query = "SELECT detection,detectionwait,destination FROM fax_incoming WHERE extension=? AND cidnum=?";
                $rows = $db->exec($query,array($extension,$cidnum));
                if(!is_array($rows)) { $rows = array(); }
                foreach($rows as $idx2=>$data) {
                    $rows[$idx2]['enabled']='yes';
                    foreach($data as $key=>$val) {
                        $fkey = 'fax_detect.'.$key;
                        $finalkey = isset($this->field_map[$fkey])?$this->field_map[$fkey]:$key;
                        unset($rows[$idx2][$key]);
                        $finalkey = substr($finalkey,11);
                        $rows[$idx2][$finalkey]=$val;
                    }
                }
                $original_results[$idx]['fax_detect']=count($rows)>0?$rows[0]:array('enabled'=>'no');
            } else {
                $original_results[$idx]['fax_detect']=array('enabled'=>'no');
            }
        }

        // Look for language (optional module)
        foreach($original_results as $idx=>$mainrow) {
            list($extension,$cidnum) = $this->routeKeysFromRow($mainrow);
            if($this->has_language==1) {
                $query = "SELECT language FROM language_incoming WHERE extension=? AND cidnum=?";
                $rows = $db->exec($query,array($extension,$cidnum));
                if(is_array($rows) && count($rows)>0) {
                    $original_results[$idx]['language']=$rows[0]['language'];
                } else {
                    $original_results[$idx]['language']='';
                }
            } else {
                $original_results[$idx]['language']='';
            }
        }

        // Look for cidlookup
        if($this->has_cidlookup==1) {
            foreach($original_results as $idx=>$mainrow) {
                list($extension,$cidnum) = $this->routeKeysFromRow($mainrow);
                $query = "SELECT cidlookup_id FROM cidlookup_incoming WHERE extension=? AND cidnum=?";
                $rows = $db->exec($query,array($extension,$cidnum));
                if(is_array($rows) && count($rows)>0) {
                    $original_results[$idx]['callerid_lookup']=$rows[0]['cidlookup_id'];
                } else {
                    $original_results[$idx]['callerid_lookup']='0';
                }
            }
        }

        // Call Recording
        if($this->has_callrecording==1) {
            foreach($original_results as $idx=>$mainrow) {
                list($extension,$cidnum) = $this->routeKeysFromRow($mainrow);
                $query = "SELECT callrecording FROM callrecording_module WHERE extension=? AND cidnum=? AND display='did'";
                $rows = $db->exec($query,array($extension,$cidnum));
                if(is_array($rows) && count($rows)>0) {
                    $original_results[$idx]['call_recording']=$rows[0]['callrecording'];
                } else {
                    $original_results[$idx]['call_recording']='';
                }
            }
        }

        $this->outputSuccess($original_results);
    }

    /**
     * Resolve DID/CID keys from a mapped inbound route row (PHP 7.4 safe).
     */
    private function routeKeysFromRow($mainrow) {
        $extension = '';
        if(isset($mainrow['extension'])) {
            $extension = (string)$mainrow['extension'];
        }
        $cidnum = '';
        if(isset($mainrow['callerid_number'])) {
            $cidnum = (string)$mainrow['callerid_number'];
        } elseif(isset($mainrow['cidnum'])) {
            $cidnum = (string)$mainrow['cidnum'];
        }
        return array($extension, $cidnum);
    }

    /**
     * Split composite extension^cidnum id; empty CID is valid.
     */
    private function splitRouteId($route_id) {
        $parts = preg_split("/\^/", (string)$route_id, 2);
        $extension = isset($parts[0]) ? $parts[0] : '';
        $cidnum = isset($parts[1]) ? $parts[1] : '';
        return array($extension, $cidnum);
    }

    /**
     * Reject non-default language settings when optional modules are absent.
     * Fax is optional: omitted fax_detect is a no-op (native fax rows are left alone).
     * Only an explicit enable request is rejected when the fax module/table is missing.
     * Must run before parent PUT/POST mutates the route.
     */
    private function rejectUnsupportedOptionalModules($input) {
        $errors = array();

        if($this->has_language==0 && isset($input['language']) && (string)$input['language'] !== '') {
            $errors[]=array(
                'status'=>'422',
                'source'=>'language',
                'detail'=>'Language module is not available on this PBX'
            );
        }

        // Omitted fax_detect must never fail validation or touch fax_incoming.
        if($this->has_fax==0 && isset($input['fax_detect']) && $this->faxDetectRequestsEnable($input['fax_detect'])) {
            $errors[]=array(
                'status'=>'422',
                'source'=>'fax_detect',
                'detail'=>'Fax detection module is not available on this PBX'
            );
        }

        if(count($errors)>0) {
            $this->dieWithErrors($errors);
        }
    }

    /**
     * True when fax_detect explicitly enables fax detection.
     * Omitted fax_detect, or enabled=no / empty enable, is a no-op and must not 422.
     */
    private function faxDetectRequestsEnable($fax_detect) {
        if(!is_array($fax_detect)) {
            return true;
        }

        $enabled = 'no';
        if(isset($fax_detect['enabled'])) {
            $enabled = strtolower(trim((string)$fax_detect['enabled']));
        }

        return ($enabled==='yes' || $enabled==='1' || $enabled==='on');
    }

    public function put($f3,$from_child) {

        $db = $f3->get('DB');

        $input = $this->parseInputData($f3);
        $this->rejectUnsupportedOptionalModules($input);

        parent::put($f3,1);

        $input = $this->transformValues($f3,$input);
        $input = $this->validateValues($f3,$input);

        //  $this->check_required_fields($f3,$input);

        $route_id = $f3->get('PARAMS.id');

        if(isset($input['fax_detect'])) {
            $this->set_fax($f3,$input,$route_id);
        }

        if(isset($input['language'])) {
            $this->set_language($f3,$input,$route_id);
        }

        if(isset($input['call_recording'])) {
            $this->set_callrecording($f3,$input,$route_id);
        }

        if(isset($input['callerid_lookup'])) {
            $this->set_cidlookup($f3,$input,$route_id);
        }

        $this->applyChanges($input);
    }

    function post($f3,$from_child) {

        $db = $f3->get('DB');

        $input = $this->parseInputData($f3);
        $this->rejectUnsupportedOptionalModules($input);

        // Always pass extension (DID), including empty string for "any DID" routes.
        if(!array_key_exists('extension', $input)) {
            $input['extension'] = '';
        }
        if(!array_key_exists('callerid_number', $input) && !array_key_exists('cidnum', $input)) {
            $input['callerid_number'] = '';
        }

        // Re-inject into F3 body so parent::post sees normalized keys.
        $f3->set('BODY', json_encode($input));

        $route_id = parent::post($f3,1);

        // Parent returns only the DID (id_field=extension). Composite identity is DID^CID.
        $extension = isset($input['extension']) ? (string)$input['extension'] : '';
        $cidnum = '';
        if(isset($input['callerid_number'])) {
            $cidnum = (string)$input['callerid_number'];
        } elseif(isset($input['cidnum'])) {
            $cidnum = (string)$input['cidnum'];
        }
        $route_id = $extension.'^'.$cidnum;

        $input = $this->transformValues($f3,$input);
        $input = $this->validateValues($f3,$input);

        if(isset($input['fax_detect'])) {
            $this->set_fax($f3,$input,$route_id);
        }

        if(isset($input['language'])) {
            $this->set_language($f3,$input,$route_id);
        }

        if(isset($input['call_recording'])) {
            $this->set_callrecording($f3,$input,$route_id);
        }

        if(isset($input['callerid_lookup'])) {
            $this->set_cidlookup($f3,$input,$route_id);
        }

        $this->applyChanges($input);

        $loc = $f3->get('REALM');
        header("Location: $loc/".$route_id, true, 201);
        die();

    }

    public function delete($f3,$from_child) {

        $errors = array();
        $db = $f3->get('DB');

        if($f3->get('PARAMS.id')=='') {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }

        // Empty DELETE bodies are valid.
        $rawBody = trim((string)$f3->get('BODY'));
        $input = array();
        if($rawBody !== '') {
            $decoded = json_decode($rawBody, true);
            if (json_last_error() !== JSON_ERROR_NONE) {
                $errors[]=array('status'=>'400','detail'=>'Could not decode JSON','code'=>json_last_error());
                $this->dieWithErrors($errors);
            }
            if(is_array($decoded)) {
                $input = $decoded;
            }
        }

        // Do not explode on commas — DIDs may contain commas in rare cases; use single composite id.
        $allids = array($f3->get('PARAMS.id'));
        if(strpos($f3->get('PARAMS.id'), ',') !== false && strpos($f3->get('PARAMS.id'), '^') === false) {
            $allids = explode(',', $f3->get('PARAMS.id'));
        }

        foreach($allids as $oneid) {
            list($extension,$cidnum) = $this->splitRouteId($oneid);

            $this->ensureIncomingMapper();
            if(!$this->module_installed || !is_object($this->data)) {
                $errors[]=array('status'=>'503','detail'=>'Database mapper is not available for this resource');
                $this->dieWithErrors($errors);
            }

            $this->data->load(array('extension=? AND cidnum=?', $extension, $cidnum));
            if($this->data->dry()) {
                $errors[]=array('status'=>'404','detail'=>'Could not find a record to delete');
                $this->dieWithErrors($errors);
            }

            try {
                $this->data->erase();
            } catch(\PDOException $e) {
                try {
                    $db->exec("DELETE FROM incoming WHERE extension=? AND cidnum=?", array($extension, $cidnum));
                } catch(\PDOException $e2) {
                    $errors[]=array('status'=>'500','detail'=>$e2->getMessage(), 'code'=>$e2->getCode());
                    $this->dieWithErrors($errors);
                }
            }

            // Clean optional satellite tables for this DID^CID.
            $this->deleteOptionalSatelliteRows($extension, $cidnum);
        }

        $this->applyChanges($input);
    }

    private function deleteOptionalSatelliteRows($extension, $cidnum) {
        $db = $this->db;
        $pairs = array(
            array($this->has_fax, 'fax_incoming'),
            array($this->has_language, 'language_incoming'),
            array($this->has_callrecording, 'callrecording_module'),
            array($this->has_cidlookup, 'cidlookup_incoming'),
        );
        foreach($pairs as $pair) {
            if(!$pair[0]) { continue; }
            try {
                $db->exec("DELETE FROM {$pair[1]} WHERE extension=? AND cidnum=?", array($extension, $cidnum));
            } catch(Exception $e) {
                // Optional module table may have been removed.
            }
        }
    }

    private function set_language($f3,$input,$route_id) {

        if($this->has_language==0) { return; }

        $db = $f3->get('DB');

        list($extension,$cidnum) = $this->splitRouteId($route_id);

        $query = "DELETE FROM language_incoming WHERE extension=? and cidnum=?";
        $rows = $db->exec($query,array($extension,$cidnum));

        if(isset($input['language']) && $input['language']<>'') {
            $query = "INSERT INTO language_incoming (extension,cidnum,language) VALUES (?,?,?)";
            $rows = $db->exec($query,array($extension,$cidnum,$input['language']));
        }
    }

    private function set_callrecording($f3,$input,$route_id) {

        if($this->has_callrecording==0) { return; }

        $db = $f3->get('DB');

        list($extension,$cidnum) = $this->splitRouteId($route_id);

        $query = "DELETE FROM callrecording_module WHERE extension=? and cidnum=?";
        $rows = $db->exec($query,array($extension,$cidnum));

        if(isset($input['call_recording']) && $input['call_recording']<>'') {
            $query = "INSERT INTO callrecording_module (extension,cidnum,callrecording,display) VALUES (?,?,?,'did')";
            $rows = $db->exec($query,array($extension,$cidnum,$input['call_recording']));
        }
    }

    private function set_cidlookup($f3,$input,$route_id) {

        if($this->has_cidlookup==0) { return; }

        $db = $f3->get('DB');

        list($extension,$cidnum) = $this->splitRouteId($route_id);

        $query = "DELETE FROM cidlookup_incoming WHERE extension=? and cidnum=?";
        $rows = $db->exec($query,array($extension,$cidnum));

        if(isset($input['callerid_lookup']) && intval($input['callerid_lookup'])>0) {
            $query = "INSERT INTO cidlookup_incoming (extension,cidnum,cidlookup_id) VALUES (?,?,?)";
            $rows = $db->exec($query,array($extension,$cidnum,$input['callerid_lookup']));
        }
    }

    private function set_fax($f3,$input,$route_id) {

        if($this->has_fax==0) { return; }

        $db = $f3->get('DB');

        $flatten_input = $this->flatten($input);

        $ENABLED=isset($flatten_input['fax_detect.enabled'])?$flatten_input['fax_detect.enabled']:'no';

        $defaults = array (
           'enabled'       => $ENABLED,
           'detection'     => 'dahdi',
           'detectionwait' => '3',
           'destination'   => ''
        );

        list($extension,$cidnum) = $this->splitRouteId($route_id);

        $query = "SELECT detection,detectionwait,destination FROM fax_incoming WHERE extension=? and cidnum=?";
        $rows = $db->exec($query,array($extension,$cidnum));
        if(!is_array($rows)) { $rows = array(); }
        foreach($rows as $row) {
            $defaults['enabled']=isset($flatten_input['fax_detect.enabled'])?$flatten_input['fax_detect.enabled']:'yes';
            foreach($row as $key=>$val) {
                $defaults[$key]=$val;
            }
        }
        $query = "DELETE FROM fax_incoming WHERE extension=? AND cidnum=?";
        $rows = $db->exec($query,array($extension,$cidnum));

        if($defaults['enabled']=='yes') {

            $field_map_reverse = array_flip($this->field_map);
            foreach($flatten_input as $key=>$val) {
                if(array_key_exists($key,$field_map_reverse)) {
                    $finalkey = substr($field_map_reverse[$key],11);
                    $defaults[$finalkey]=$val;
                } 
            }
            $query = "INSERT INTO fax_incoming (cidnum,extension,detection,detectionwait,destination) VALUES (?,?,?,?,?)";
            $rows = $db->exec($query,array($cidnum,$extension,$defaults['detection'],$defaults['detectionwait'],$defaults['destination']));
        }

    }

    protected function check_cidlookup($data) {
        $errors = array();

        if($this->has_cidlookup==0) { return $data; }
        if(!in_array($data,$this->valid_cid_lookups)) {
            $errors[]=array('status'=>'422','source'=>'callerid_lookup','detail'=>'Invalid CID source ID');
            $this->dieWithErrors($errors);
        }
        return $data;
    }

    public function checked($data) {
        if($data==1 || $data=="1" || $data==strtolower("on") || $data==strtolower("yes")) { return 'CHECKED'; } else { return ''; }
    }

    public function presentation_checked($data) {
        if($data=='CHECKED') { return 'yes'; } else { return 'no'; }
    }

}
