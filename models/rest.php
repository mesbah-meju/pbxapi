<?php

class rest {

    protected $db;
    protected $data;
    protected $table = "";

    protected $id_field        = 'id';
    protected $name_field      = 'name';
    protected $extension_field = '';
    protected $search_field    = '';

    protected $condition                = null;
    protected $list_fields              = array();
    protected $field_map                = array();
    protected $initial_exten_n          = '200';
    protected $defaults                 = array();
    protected $transforms               = array();
    protected $presentationTransforms  = array();
    protected $validations              = array();
    protected $special_unique_condition = '';

    protected $context               = 'from-did-direct';
    protected $category              = '';
    protected $provides_destinations = false;

    protected $used_extensions       = array();
    protected $get_all               = 0;

    protected $module_installed      = true;

    /**
     * Explicit human-readable fields permitted for write (mass-assignment guard).
     * Empty array = derive from field_map values + extension/name/defaults/required.
     */
    protected $writable_fields = array();

    /**
     * When true and REDACT_SECRETS_DEFAULT is enabled, GET responses redact secrets
     * unless include_secrets=1 is requested with the secrets permission.
     */
    protected $redact_secrets_in_responses = true;

    protected $http_errors = array(
        '400'=>'400 Bad Request',
        '404'=>'404 Not Found',
        '405'=>'405 Method Not Allowed',
        '409'=>'409 Conflict',
        '422'=>'422 Unprocessabel Entity',
        '500'=>'500 Internal Server Error',
        '502'=>'502 Bad Gateway',
        '503'=>'503 Service Unavailable',
        '507'=>'507 Insufficient Storage'
     );

    function __construct($f3, $ami_connect=0, $sql_mapper=1) {

        $errors = array();
        $this->db = $f3->get('DB');

        security::applyCors($f3);

        // If not authorized it will die out with 403 Forbidden
        $localauth = new authorize();
        $localauth->authorized($f3);

        if($sql_mapper==1) {

            if (security::safeSqlIdent($this->table) === false
                || security::safeSqlIdent($this->id_field) === false) {
                $this->module_installed = false;
            } else {
                $query = "DESC `".$this->table."`";
                try {
                    $this->db->exec($query);
                } catch(\PDOException $e) {
                    $this->module_installed = false;
                }
            }

        }

        if($sql_mapper==1 && $this->module_installed == true) {
            // Schema preparation is installer-managed. Requests never ALTER tables.

            try {
                $this->data = new DB\SQL\Mapper($this->db,$this->table);
            } catch(Exception $e) {
                $msg  = $e->getMessage();
                $code = $e->getCode();
                $errors[]=array('status'=>'500','detail'=>$msg, 'code'=>$code);
                $this->dieWithErrors($errors);
            }

            if($this->extension_field<>'') {
                $this->field_map[$this->extension_field]='extension';
            }

            if($this->name_field<>'') {
                $this->field_map[$this->name_field]='name';
            }
        }

        if($ami_connect==1) {
            if(!$f3->exists('AMI')) {
                $mgruser = $f3->get('MGRUSER');
                $mgrpass = $f3->get('MGRPASS');
                if ($mgruser === null || $mgruser === '' || $mgrpass === null || $mgrpass === '') {
                    $errors[] = array('status'=>'503','detail'=>'AMI credentials are not configured');
                    $this->dieWithErrors($errors);
                }
                $ami = new asteriskmanager();
                $res = $ami->connect('localhost', $mgruser, $mgrpass, 'off', $errors);
                if(!$res) {
                    $this->dieWithErrors($errors);
                }
                $f3->set('AMI', $ami);
            }
        }

    }

    /**
     * Human-readable field names allowed for POST/PUT mass assignment.
     */
    protected function getWritableHumanFields() {
        if (is_array($this->writable_fields) && count($this->writable_fields) > 0) {
            return array_values(array_unique($this->writable_fields));
        }
        // No explicit map: rely on SQL mapper column filter only (still blocks unknown DB columns).
        if (count($this->field_map) === 0
            && count($this->defaults) === 0
            && !isset($this->required_fields)) {
            return null;
        }
        $allowed = array_values($this->field_map);
        if ($this->extension_field !== '') {
            $allowed[] = 'extension';
        }
        if ($this->name_field !== '') {
            $allowed[] = 'name';
        }
        foreach (array_keys($this->defaults) as $k) {
            $allowed[] = $k;
        }
        if (isset($this->required_fields)) {
            if (is_array($this->required_fields)) {
                $allowed = array_merge($allowed, $this->required_fields);
            } else {
                $allowed = array_merge($allowed, preg_split('/,/', $this->required_fields));
            }
        }
        $allowed[] = 'reload';
        $allowed[] = 'id';
        return array_values(array_unique($allowed));
    }

    protected function restrictWritableInput($input) {
        $allowed = $this->getWritableHumanFields();
        if ($allowed === null) {
            return is_array($input) ? $input : array();
        }
        return security::filterWritableFields($input, $allowed);
    }

    /**
     * Returns a single record or a collection from a REST GET request
     */
    function get($f3, $from_child) {

        $errors = array();

        if(!$this->module_installed) {
            $this->outputSuccess(array());
        }

        $paramid = $f3->get('PARAMS.id');

        // GET record or collection
        if($paramid=='' || $this->get_all==1) {
            // whole collection
            // we would never have a too big of collection, so store in memory for simplicity?

            $list = $this->data->find($this->condition);
            $results = array();

            foreach ($list as $obj) {

                $record    = array();
                $propid    = $this->id_field;
                $propname  = $this->name_field;
                $extenname = $this->extension_field;

                if($this->special_unique_condition<>'') {
                    $strcond=array();
                    $conditionfields = preg_split("/,/",$this->special_unique_condition);
                    foreach($conditionfields as $field) {
                        $strcond[] = $obj->$field;
                    }
                    $record['id'] = implode("^",$strcond);
                } else {
                    $record['id'] = $obj->$propid;
                }

                $record['name']   = $obj->$propname;
                if($extenname<>'') {
                    $record['extension']   = $obj->$extenname;
                }

                foreach ($this->list_fields as $extrafield) {
                    $val = $obj->$extrafield;
                    if(is_null($val)) { $val=''; }
                    $record[$extrafield] = $val;

                    if(isset($this->field_map[$extrafield])) {
                        unset($record[$extrafield]);
                        $record[$this->field_map[$extrafield]]=$val;
                    }
                }

                // Consider QUERY url fields as comma separated list of fields to show (besides default ones in controller)
                parse_str($f3->QUERY, $qparams);
                if(isset($qparams['fields'])) {

                    $otherfields=array();
                    if($qparams['fields']=='*') {
                        // Cast the current row mapper ($obj), not the parent cursor.
                        $allfields = $obj->cast();
                        foreach($allfields as $key=>$val) {
                            $otherfields[]=isset($this->field_map[$key])?$this->field_map[$key]:$key; // stores human readable field name
                        }
                    } else {
                        $otherfields = $f3->split($qparams['fields']);
                    }

                    $field_map_reverse = array_flip($this->field_map);
                    foreach ($otherfields as $extrafield) {
                        $realfield = isset($field_map_reverse[$extrafield])?$field_map_reverse[$extrafield]:$extrafield;
                        if(isset($obj->$realfield)) {
                            $record[$extrafield] = $obj->$realfield;
                            if($extrafield<>$realfield) {
                                unset($record[$realfield]);
                            }
                        }
                    }
                }

                $record = $this->presentationTransformValues($f3,$record);
                $record = $this->unflatten($record);
                $results[]=$record;

            }

            // for security reasons we wrap results array into one object
            // https://www.owasp.org/index.php/AJAX_Security_Cheat_Sheet#Always_return_JSON_with_an_Object_on_the_outside

            if(is_array($from_child)) {
                $this->outputSuccess($results);
            } else {
               // return data to child class
               return $results;
            }

        } else {

            // individual record
            if(!$this->module_installed || !is_object($this->data)) {
                $errors[]=array('status'=>'503','detail'=>'Database mapper is not available for this resource');
                $this->dieWithErrors($errors);
            }

            if($this->special_unique_condition <> '') {
                $strcond=array();
                $conditionfields = preg_split("/,/",$this->special_unique_condition);
                foreach($conditionfields as $field) {
                   $field = security::safeSqlIdent(trim($field));
                   if ($field === false) {
                        $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                        $this->dieWithErrors($errors);
                   }
                   $strcond[] = "`$field`=?";
                }

                $condparameters = preg_split("/\^/",$f3->get('PARAMS.id'), count($conditionfields));
                if(count($condparameters) < count($conditionfields)) {
                    $condparameters = array_pad($condparameters, count($conditionfields), '');
                }

                if(count($conditionfields)<>count($condparameters)) {
                    // if special condition id does not match the fields defined, return not found
                    $errors[]=array('status'=>'404','detail'=>'Combined ID count does not match resource definition. Required: '.count($conditionfields).', passed: '.count($condparameters));
                    $this->dieWithErrors($errors);
                }

                $this->data->load(array(implode(" AND ",$strcond),$condparameters));
            } else {
                $this->data->load(array($this->id_field.'=?',$f3->get('PARAMS.id')));
            }

            if ($this->data->dry()) {

                $errors[]=array('status'=>'404','detail'=>'Record not found');
                $this->dieWithErrors($errors);

            } else {

                $final = array();
                $final['results'] = $this->data->cast();

                $propid    = $this->id_field;
                $propname  = $this->name_field;
                $propexten = $this->extension_field;

                unset($final['results'][$propid]);
                unset($final['results'][$propname]);

                if($this->special_unique_condition<>'') {
                    $strcond=array();
                    $conditionfields = preg_split("/,/",$this->special_unique_condition);
                    foreach($conditionfields as $field) {
                        $strcond[] = $this->data->$field;
                    }
                    $final['results']['id'] = implode("^",$strcond);
                } else {
                    $final['results']['id'] = $this->data->$propid;
                }

                $final['results']['name'] = $this->data->$propname;

                if($propexten<>'') {
                    $final['results']['extension'] = $this->data->$propexten;
                }

                foreach($final['results'] as $key=>$val) {
                    if(isset($this->field_map[$key])) {
                        unset($final['results'][$key]);
                        $final['results'][$this->field_map[$key]]=$val;
                    }
                }
                $record = $this->presentationTransformValues($f3,$final['results']);
                $record = $this->unflatten($record);

                // even with 1 entry, we return an array for consistency
                $results = array($record);

                if(is_array($from_child)) {
                    $this->outputSuccess($results);
                } else {
                    return $results;
                }

            }
        }
    }

    /**
     * Inserts a new record into DB from a REST POST request
     */
    function post($f3,$from_child) {

        $errors = array();

        $db  = $f3->get('DB');

        $loc = $f3->get('REALM');

        if($f3->get('PARAMS.id')<>'') {
            $errors[]=array('status'=>'400','detail'=>'We refuse to insert a record if a resource id is passed. For update use the PUT method instead.');
            $this->dieWithErrors($errors);
        }

        $input = $this->parseInputData($f3);
        $input = $this->flatten($input);
        $input = $this->restrictWritableInput($input);
        $this->checkRequiredFields($input);

        // Get next extension number from proper table, filling gaps if any and only if extension was not specified
        $extenfield = $this->extension_field;
        if($extenfield<>'' && !isset($input['extension'])) {
            $extenfield = security::safeSqlIdent($extenfield);
            $tableIdent = security::safeSqlIdent($this->table);
            if ($extenfield === false || $tableIdent === false) {
                $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                $this->dieWithErrors($errors);
            }
            $query = "SELECT cast(`$extenfield` AS unsigned)+1 AS extension FROM `".$tableIdent."` mo WHERE NOT EXISTS ";
            $query.= "(SELECT NULL FROM `".$tableIdent."` mi WHERE cast(mi.`$extenfield` AS unsigned) = CAST(mo.`$extenfield` AS unsigned)+ 1) ";
            $query.= "ORDER BY CAST(`$extenfield` AS unsigned) LIMIT 1";
            $rows  = $this->db->exec($query);
            $EXTEN = $rows[0]['extension'];
            if($EXTEN=='') { $EXTEN=$this->initial_exten_n; }
            $input['extension'] = $EXTEN;
        }

        // Transform values passed if needed
        $input = $this->transformValues($f3,$input);
        $input = $this->validateValues($f3,$input);

        // Set default values if not passed via request, defaults uses the mapped/human readable field name
        $input = $this->setDefaults($f3,$input);

        // Set real table field names
        $field_map_reverse = array_flip($this->field_map);
        foreach($input as $key=>$val) {
            if(array_key_exists($key,$field_map_reverse)) {
                unset($input[$key]);
                $input[$field_map_reverse[$key]]=$val;
            }
        }

        // Only copy columns that exist on the mapper (mass-assignment guard).
        if (is_object($this->data)) {
            $columns = array_fill_keys(array_keys($this->data->cast()), true);
            foreach (array_keys($input) as $col) {
                if ($col === 'reload') {
                    continue;
                }
                if (!isset($columns[$col])) {
                    unset($input[$col]);
                }
            }
        }

        $f3->set('INPUT',$input);

        try {

            $this->data->copyFrom('INPUT');
            $this->data->save();

            if(isset($this->data->id)) {
                $mapid = $this->data->id;
            } else {
                $mapid = $this->data[$this->id_field];
            }

            if(is_array($from_child)) {

                $this->applyChanges($input);
                // 201 CREATED
                header("Location: $loc/$mapid", true, 201);
                die();

            } else {
                return $mapid;
            }

        } catch(\PDOException $e) {

            $err = $e->errorInfo;
            $msg = $e->getMessage();

            if ($e->getCode() != 23000) {
                // when trying to insert duplicate
                $errors[]=array('status'=>'409','detail'=>$msg);
            } else {
                // on other errors
                $errors[]=array('status'=>'400','detail'=>$msg);
            }
            $this->dieWithErrors($errors);
        }
    }

    /**
     * Updates an existing record on DB from a REST PUT request
     */
    function put($f3,$from_child) {

        $errors = array();

        if($f3->get('PARAMS.id')=='') {
            $errors[]=array('status'=>'405','detail'=>'Unable to update. Missing record id');
            $this->dieWithErrors($errors);
        }

        // GET short-circuits when the mapper is missing; PUT must not fatal on null $this->data.
        if(!$this->module_installed || !is_object($this->data)) {
            $errors[]=array('status'=>'503','detail'=>'Database mapper is not available for this resource');
            $this->dieWithErrors($errors);
        }

        if($this->special_unique_condition <> '') {
            $strcond=array();
            $conditionfields = preg_split("/,/",$this->special_unique_condition);
            foreach($conditionfields as $field) {
               $field = security::safeSqlIdent(trim($field));
               if ($field === false) {
                    $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                    $this->dieWithErrors($errors);
               }
               $strcond[] = "`$field`=?";
            }

            // Keep empty trailing segment (DID with no CID → "extension^") as a real bind value.
            $condparameters = preg_split("/\^/",$f3->get('PARAMS.id'), count($conditionfields));
            if(count($condparameters) < count($conditionfields)) {
                $condparameters = array_pad($condparameters, count($conditionfields), '');
            }

            if(count($conditionfields)<>count($condparameters)) {
                // if special condition id does not match the fields defined, return not found
                $errors[]=array('status'=>'404','detail'=>'Combined ID count does not match resource definition. Required: '.count($conditionfields).', passed: '.count($condparameters));
                $this->dieWithErrors($errors);
            }

            $this->data->load(array(implode(" AND ",$strcond),$condparameters));

        } else {
            $this->data->load(array($this->id_field.'=?',$f3->get('PARAMS.id')));
        }

        if ($this->data->dry()) {
            $errors[]=array('status'=>'404','detail'=>'Could not find a record to update');
            $this->dieWithErrors($errors);
        }

        $input = $this->parseInputData($f3);
        $input = $this->flatten($input);
        $input = $this->restrictWritableInput($input);
        $input = $this->transformValues($f3,$input);
        $input = $this->validateValues($f3,$input);

        $field_map_reverse = array_flip($this->field_map);
        foreach($input as $key=>$val) {
            if(array_key_exists($key,$field_map_reverse)) {
                unset($input[$key]);
                $input[$field_map_reverse[$key]]=$val;
            }
        }

        if (is_object($this->data)) {
            $columns = array_fill_keys(array_keys($this->data->cast()), true);
            // Never allow primary key overwrite via mass assignment.
            unset($columns[$this->id_field]);
            foreach (array_keys($input) as $col) {
                if ($col === 'reload') {
                    continue;
                }
                if (!isset($columns[$col])) {
                    unset($input[$col]);
                }
            }
        }

        $f3->set('INPUT',$input);

        try {
            $this->data->copyFrom('INPUT');
            $this->data->update();
        } catch(\PDOException $e) {
            $msg  = $e->getMessage();
            $code = $e->getCode();
            $errors[]=array('status'=>'400','detail'=>$msg,'code'=>$code);
            $this->dieWithErrors($errors);
        }

        if(is_array($from_child)) {
            $this->applyChanges($input);
        }

    }

    /**
     * Delete one or more records from DB from a REST DELETE request
     */
    function delete($f3,$from_child) {

        $errors=array();

        if($f3->get('PARAMS.id')=='') {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }

        $allids = explode(",",$f3->get('PARAMS.id'));

        foreach($allids as $oneid) {

            if(!$this->module_installed || !is_object($this->data)) {
                $errors[]=array('status'=>'503','detail'=>'Database mapper is not available for this resource');
                $this->dieWithErrors($errors);
            }

            if($this->special_unique_condition <> '') {
                $strcond=array();
                $conditionfields = preg_split("/,/",$this->special_unique_condition);
                foreach($conditionfields as $field) {
                   $field = security::safeSqlIdent(trim($field));
                   if ($field === false) {
                        $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                        $this->dieWithErrors($errors);
                   }
                   $strcond[] = "`$field`=?";
                }

                $condparameters = preg_split("/\^/",$oneid, count($conditionfields));
                if(count($condparameters) < count($conditionfields)) {
                    $condparameters = array_pad($condparameters, count($conditionfields), '');
                }

                if(count($conditionfields)<>count($condparameters)) {
                    // if special condition id does not match the fields defined, return not found
                    $errors[]=array('status'=>'404','detail'=>'Combined ID count does not match resource definition. Required: '.count($conditionfields).', passed: '.count($condparameters));
                    $this->dieWithErrors($errors);
                }

                $this->data->load(array(implode(" AND ",$strcond),$condparameters));

            } else {
                $this->data->load(array($this->id_field.'=?',$oneid));
            }

            if ($this->data->dry()) {
                $errors[]=array('status'=>'404','detail'=>'Could not find a record to delete');
                $this->dieWithErrors($errors);
            }

            try {
                $this->data->erase();
            } catch(\PDOException $e) {

                $tableIdent = security::safeSqlIdent($this->table);
                $idIdent = security::safeSqlIdent($this->id_field);
                if ($tableIdent === false || $idIdent === false) {
                    $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                    $this->dieWithErrors($errors);
                }
                $query = "DELETE FROM `".$tableIdent."` WHERE `".$idIdent."`=?";
                try {
                    $this->db->exec($query,array($oneid));
                } catch(\PDOException $e) {
                    $msg  = $e->getMessage();
                    $code = $e->getCode();
                    $errors[]=array('status'=>'500','detail'=>$msg, 'code'=>$code);
                    $this->dieWithErrors($errors);
                }
            }

        }

        if(!is_array($from_child)) {
           $this->applyChanges($input);
        }
    }

    public function search($f3, $from_child) {

        $errors=array();

        if($f3->get('PARAMS.term')=='') {
            $errors[]=array('status'=>'405','detail'=>'Search term not provided');
            $this->dieWithErrors($errors);
        }

        if($this->search_field=='') { $this->search_field = $this->name_field; }

        if(preg_match("/,/",$this->search_field)) {
            $parts = preg_split("/,/",$this->search_field);
            $sfields = array();
            $sterms = array();
            foreach($parts as $myfield) {
                $myfield = security::safeSqlIdent(trim($myfield));
                if ($myfield === false) {
                    $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                    $this->dieWithErrors($errors);
                }
                $sfields[] = '`'.$myfield.'` LIKE ? ';
                $sterms[] = "%".$f3->get('PARAMS.term')."%";
            }
            $ffield = implode(" OR ",$sfields);
            $list = $this->data->find(array($ffield,$sterms));
        } else {
            $searchField = security::safeSqlIdent($this->search_field);
            if ($searchField === false) {
                $errors[]=array('status'=>'500','detail'=>'Invalid resource identifier');
                $this->dieWithErrors($errors);
            }
            $list = $this->data->find(array('`'.$searchField.'` LIKE ?',"%".$f3->get('PARAMS.term')."%"));
        }

        $results = array();

        foreach ($list as $obj) {
            $record = array();

            $propid    = $this->id_field;
            $propname  = $this->name_field;
            $extenname = $this->extension_field;

            $record['id']          = $obj->$propid;
            $record['name']        = $obj->$propname;
            if($extenname<>'') {
                $record['extension']   = $obj->$extenname;
            }
            if(isset($obj->destination)) {
                $record['destination'] = $obj->destination;
            }

            // Consider QUERY url fields as comma separated list of fields to show (besides default ones in controller)

            parse_str($f3->QUERY, $qparams);
            if(isset($qparams['fields'])) {

                $otherfields=array();
                if($qparams['fields']=='*') {
                    $allfields = $this->data->cast();
                    foreach($allfields as $key=>$val) {
                        $otherfields[]=isset($this->field_map[$key])?$this->field_map[$key]:$key; // stores human readable field name
                    }
                } else {
                    $otherfields = $f3->split($qparams['fields']);
                }

                $field_map_reverse = array_flip($this->field_map);
                foreach ($otherfields as $extrafield) {
                    $realfield = isset($field_map_reverse[$extrafield])?$field_map_reverse[$extrafield]:$extrafield;
                    if(isset($obj->$realfield)) {
                        $record[$extrafield] = $obj->$realfield;
                        if($extrafield<>$realfield) {
                            unset($record[$realfield]);
                        }
                    }
                }
            }

            $record = $this->presentationTransformValues($f3,$record);

            $results[]=$record;
        }

        // for security reasons we wrap results array into one object
        // https://www.owasp.org/index.php/AJAX_Security_Cheat_Sheet#Always_return_JSON_with_an_Object_on_the_outside

        if(is_array($from_child)) {
            $this->outputSuccess($results);
        } else {
            return $results;
        }
    }

    /**
     * Returns an array with all possible destinations (context,extension,priority)
     * including name and extension number if appropriate
     */
    public function getDestinations($f3) {
        $ret = array();

        if(!$this->module_installed) {
            return $ret;
        }

        if($this->provides_destinations == true) {
            $this->get_all=1;
            $res = $this->get($f3,1);
            $this->get_all=0;
            $entity = ($this->category<>'')?$this->category:get_class($this);
            foreach($res as $key=>$val) {
                if($this->extension_field<>'') {
                    $ext = $val['extension'];
                    $ret[$entity][]=array('name'=>'<'.$ext.'> '.$val['name'], 'destination'=>$this->context.','.$ext.',1', "extension"=>$val['extension']);
                } else {
                    $ext = $val['id'];
                    $ret[$entity][]=array('name'=>'<'.$ext.'> '.$val['name'], 'destination'=>$this->context.','.$ext.',1');
                }
            }
        }
        return $ret;
    }

    /**
     * Returns all existing extension numbers  used by the entity/class
     */
    public function getExtensions($f3) {
        $ret = array();
        $callingClass = $this->getCallingClass();
        if($this->extension_field=='') {
            return $ret;
        }
        $this->get_all=1;
        $res = $this->get($f3,1);
        $this->get_all=0;
        foreach($res as $key=>$val) {
            $ret[] = $val['extension'];
        }
        return $ret;
    }

    /**
     * Fills fields with default values if they were not provided in input request
     */
    public function setDefaults($f3,$input) {
        foreach($this->defaults as $key=>$val) {
            if(!isset($input[$key])) {
                $input[$key]=$this->defaults[$key];
            }
        }
        return $input;
    }

    /**
     * Transform input values before they are submitted to DB,
     * like imploding an array into a comma separated list.
     * The transform array should be set with callbacks to functions to preform
     * the transformation.
     */
    public function transformValues($f3,$input) {
        // Transform passed values if there are any transform callbacks defined
        // like imploding an array into a comma separated list

        foreach($input as $key=>$val) {
            if(preg_match("/([^\.]*)\.(\d+)/",$key,$matches)) {
                $parts = preg_split("/\./",$key);
                array_pop($parts);
                array_pop($parts);
                $root = implode(".",$parts);
                // is a flattened array, need to convert to one input value with array instead of individual field.x values for transformations
                unset($input[$key]);
                if($root<>'') {
                    $arrkey = $root.".".$matches[1];
                } else {
                    $arrkey = $matches[1];
                }
                if(!isset($input[$arrkey])) { $input[$arrkey]=array(); }
                array_push($input[$arrkey],$val);
            }
        }

        foreach($this->transforms as $key=>$val) {
            if(method_exists($this,$val) && isset($input[$key])) {
                $input[$key]=$this->$val($input[$key]);
            }
        }
        return $input;
    }

    /**
     * Transform values retrieved from DB to present them modified,
     * like exploding a comma separated string into an array.
     */
    public function presentationTransformValues($f3,$input) {
        foreach($this->presentationTransforms as $key=>$val) {
            if(method_exists($this,$val) && isset($input[$key])) {
                $input[$key]=$this->$val($input[$key]);
            }
        }
        return $input;
    }

    /**
     * Validates passed values. Ends with error in case of failure
     * Validation callback can modfiy/transform the returned value
     * or perform type casting
     */
    public function validateValues($f3,$input) {
        $errors=array();
        foreach($this->validations as $key=>$val) {
            if(isset($input[$key])) {
                if(is_array($val)) {
                    if(!in_array($input[$key],$val)) {
                        $errors[]=array('status'=>'422','source'=>$key,'detail'=>'Not in list of allowed values');
                    }
                } else {
                    if(method_exists($this,$val)) {
                        $input[$key]=$this->$val($input[$key],$key,$errors,$input);
                    }
                }
            }
        }
        if(count($errors)>0) {
            $this->dieWithErrors($errors);
        }
        return $input;
    }

    /**
     * Gets post data either via headers or in request body in case
     * of JSON format.
     *
     * Empty JSON bodies (common for DELETE with Content-Type: application/json)
     * are treated as an empty object, not a decode failure.
     */
    public function parseInputData($f3) {
        $errors=array();
        $contentType = strtolower(trim((string)$f3->get('SERVER.CONTENT_TYPE')));
        $isJson = ($contentType === 'application/json'
            || strpos($contentType, 'application/json;') === 0);
        $body = $f3->get('BODY');
        $body = is_string($body) ? trim($body) : '';

        if($isJson) {
            if($body === '') {
                return array();
            }
            $input = json_decode($body, true);
            if(json_last_error() !== JSON_ERROR_NONE) {
                $error = json_last_error();
                $errors[]=array('status'=>'400','detail'=>'Could not decode JSON','code'=>$error);
                $this->dieWithErrors($errors);
            }
            if(!is_array($input)) {
                return array();
            }
            return $input;
        }

        $input = array();
        parse_str($body, $input);
        return is_array($input) ? $input : array();
    }

    /**
     * If reload is set to true, run the apply changs method for IssabelPBX
     * to regenerate the dialplan and config files
     */
    public function applyChanges($input) {
        // run privileged apply changes
        $reload=1;
        if(isset($input['reload'])) {
            if($input['reload']!=1 && $input['reload']!='true') {
                $reload=0;
            }
        }
        if($reload==1) {
            $f3 = \Base::instance();
            if (!security::hasPermission($f3, security::PERM_RELOAD)
                && !security::hasPermission($f3, security::PERM_WRITE)
                && !security::hasPermission($f3, security::PERM_ADMIN)) {
                security::logEvent('authorization_failure', array(
                    'reason' => 'reload_denied',
                    'resource' => get_class($this)
                ));
                return;
            }
            security::logEvent('config_mutation', array(
                'action' => 'applychanges',
                'resource' => get_class($this),
                'user' => (string)$f3->get('AUTH_USER')
            ));
            if(is_file("/usr/share/issabel/privileged/applychanges")) {
                // Fixed helper argv only — no user input in the command line.
                $sComando = '/usr/bin/issabel-helper applychanges';
                $output = $ret = NULL;
                exec($sComando, $output, $ret);
            }
        }
    }

    /**
     * Flatten multi dimensional associate arraya by concatenating keys
     */
    protected function flatten($array, $prefix = '') {

        $result = array();

        if(!is_array($array)) { return $result; }

        foreach($array as $key=>$value) {
            if(is_array($value)) {
                if(count($value)==0) {
                    $result[$prefix . $key] = array();
                } else {
                    $result = $result + $this->flatten($value, $prefix . $key . '.');
                }
            }
            else {
                $result[$prefix . $key] = $value;
            }
        }
        return $result;
    }

    /**
     * Unflatten dotted variables into array
     */
    protected function unflatten( $collection ) {
        $collection = (array) $collection;

        $output = array();

        foreach ( $collection as $key => $value ) {
            $this->arraySet( $output, $key, $value );
            if ( is_array( $value ) && ! strpos( $key, '.' ) ) {
                $nested = $this->unflatten( $value );
                $output[$key] = $nested;
            }
        }

        return $output;
    }

    /**
     * Helper function used by unflatten
     */
    protected function arraySet( &$array, $key, $value ) {

        if(is_null($key)) { return $array = $value; }
        $keys = explode('.',$key);

        while(count($keys)>1) {
            $key = array_shift( $keys );
            if (!isset($array[$key]) || !is_array($array[$key])) {
                $array[$key] = array();
            }
            $array =& $array[$key];
        }

        $array[array_shift( $keys )] = $value;
        return $array;
    }

    /**
     * Returns the calling class name
     */
    protected function getCallingClass() {

       $trace = debug_backtrace();

        // Get the class that is asking for who awoke it
        $class = $trace[1]['class'];

        // +1 to i cos we have to account for calling this function
        for ( $i=1; $i<count( $trace ); $i++ ) {
            if ( isset( $trace[$i] ) ) {
                 if ( $class != $trace[$i]['class'] ) {
                     return $trace[$i]['class'];
                 }
            }
        }
    }

    protected function outputSuccess($data) {
        header('Content-Type: application/json;charset=utf-8');
        $f3 = \Base::instance();
        // Redact only when configured; wantsSecrets() is true by default for compatibility.
        if ($this->redact_secrets_in_responses && is_array($data) && $f3->get('REDACT_SECRETS_DEFAULT')) {
            $allow = security::wantsSecrets($f3);
            $data = security::redactSecrets($data, $allow);
        }
        $final=array();
        $final['status']  = 'success';
        $final['results'] = $data;
        array_walk_recursive($final,function(&$item){
            if (is_bool($item) || is_null($item)) {
                $item = $item ? '1' : '';
                return;
            }
            if (!is_scalar($item)) {
                return;
            }
            $item=strval($item);
        });
        echo json_encode($final);
        die();
    }

    protected function dieWithErrors($errors) {

        $allstatuses = array();
        $final       = array();
        $status      = 'fail';

        foreach($errors as $idx=>$data) {
            if(!is_array($data)) {
                continue;
            }
            // Never leak SQLSTATE / PDO / filesystem details to API clients.
            if(isset($data['detail'])) {
                $errors[$idx]['detail'] = $this->sanitizePublicErrorDetail($data['detail'], isset($data['status'])?$data['status']:'500');
            }
            if(isset($data['code']) && (string)$data['status']==='500') {
                unset($errors[$idx]['code']);
            }
            $allstatuses[$data['status']]=1;
            if($data['status']=='500') { $status='error'; }
        }

        if(count($allstatuses)>1) {
            $error_status='400';
        } else {
            // only one error code, die with actual error code
            $error_status=key($allstatuses);
        }

        if($error_status===null || $error_status==='' || !isset($this->http_errors[$error_status])) {
            $error_status='500';
        }

        header('Content-Type: application/json;charset=utf-8');
        header($_SERVER['SERVER_PROTOCOL'] . ' '.$this->http_errors[$error_status], true, $error_status);
        $final['status'] = $status;
        $final['errors'] = array_values($errors);
        echo json_encode($final);
        die();
    }

    /**
     * Strip SQL / path / credential leakage from error payloads while keeping validation messages.
     */
    protected function sanitizePublicErrorDetail($detail, $status='500') {
        $detail = is_scalar($detail) ? (string)$detail : 'Unexpected error';
        $sensitive = (
            stripos($detail, 'SQLSTATE') !== false
            || stripos($detail, 'SQL syntax') !== false
            || stripos($detail, 'PDOException') !== false
            || stripos($detail, 'mysql') !== false
            || stripos($detail, '/etc/') !== false
            || stripos($detail, 'password') !== false
            || stripos($detail, 'Access denied for user') !== false
            || stripos($detail, 'Stack trace') !== false
            || stripos($detail, 'Base table or view not found') !== false
        );
        if($sensitive) {
            return 'A database error occurred while processing the request.';
        }
        return $detail;
    }

    protected function checkRequiredFields($input) {

        $errors = array();

        if(!isset($this->required_fields)) {
            return;
        }

        $checkfields=array();

        if(!is_array($this->required_fields)) {
            $checkfields = preg_split("/,/",$this->required_fields);
        } else {
            $checkfields = $this->required_fields;
        }

        foreach($checkfields as $field) {
            if(!isset($input[$field])) {
                $errors[]=array('status'=>'422','source'=>$field,'detail'=>'Required field missing');
            }
        }

        if(count($errors)>0) {
            $this->dieWithErrors($errors);
        }
    }

    protected function dieExtensionDuplicate($f3,$extension) {

        $db = $f3->get('DB');

        $used_extensions = $this->getExtensions($f3);
        $getextensions = array('extensions','queues','ringgroups','conferences','parkinglots','customextensions','featurecodes');
        foreach($getextensions as $elm) {
           if($elm<>get_called_class()) {
               $obj[$elm] = new $elm($f3);
               $used_extensions = array_merge($used_extensions, $obj[$elm]->getExtensions($f3));
           }
        }

        if(in_array($extension,$used_extensions)) {
            $errors = array(array('status'=>'409','detail'=>'Extension number already in use'));
            $this->dieWithErrors($errors);
        }

        return true;

    }

    protected function setGetAll($data) {
        $this->get_all=$data;
    }

}
