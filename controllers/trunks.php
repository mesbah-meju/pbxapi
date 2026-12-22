<?php

class trunks extends rest {
    protected $table      = "trunks";
    protected $id_field   = 'trunkid';
    protected $name_field = 'name';
    // Include outcid so collection GET exposes outbound_callerid for ERP sync/import.
    // maxchans/disabled are also mapped by ERP trunk synchronization.
    protected $list_fields = array('tech','channelid','outcid','maxchans','disabled');
    protected $extension_field = '';

    protected $provides_destinations = true;
    protected $context               = 'ext-trunk';
    protected $category              = 'Trunks';

    protected $peer_technologies = array('sip', 'iax');

    private function peerTechTable($tech) {
        $tech = strtolower((string)$tech);
        if (!in_array($tech, $this->peer_technologies, true)) {
            return false;
        }
        return security::allowedTechTable($tech);
    }

    protected $pjsip_keys = array(
        'username',
        'secret',
        'authentication',
        'registration',
        'server',
        'port',
        'context',
        'transport',
        'dtmf_mode',
        'from_domain',
        'from_user',
        'contact_user',
        'retry_interval',
        'max_retries',
        'expiration',
        'qualify_frequency',
        'media_encryption',
        'rtp_symmetric',
        'rewrite_contact',
        'inband_progress',
        'auth_rejection_permanent',
        'direct_media',
        'trust_id_inbound',
        't38_udptl',
        't38_udptl_nat',
        't38_udptl_ec',
        'fax_detect',
        'match',
        'support_path',
        'outbound_proxy',
        'codecs',
        'user_eq_phone',
        'stir_shaken'
    );

    protected $pjsip_defaults = array(
        'authentication' => 'outbound',
        'registration' => 'send',
        'context' => 'from-pstn',
        'transport' => 'transport-udp',
        'codecs' => 'ulaw,alaw,gsm',
        'qualify_frequency' => '60',
        'support_path' => 'no',
        'direct_media' => 'no',
        'rtp_symmetric' => 'yes',
        'rewrite_contact' => 'yes',
        'dtmf_mode' => 'auto',
        'trust_id_inbound' => 'no',
        'fax_detect' => 'no',
        't38_udptl' => 'no',
        't38_udptl_nat' => 'no',
        't38_udptl_ec' => 'none',
        'media_encryption' => 'no',
        'user_eq_phone' => 'no',
        'auth_rejection_permanent' => 'no',
        'max_retries' => '10',
        'retry_interval' => '60',
        'expiration' => '3600',
        'inband_progress' => 'no',
        'port' => '5060'
    );

    protected $field_map = array(
        'tech'               => 'technology',
        'channelid'          => 'channel_name',
        'usercontext'        => 'user_context',
        'maxchans'           => 'maximum_channels',
        'outcid'             => 'outbound_callerid',
        'keepcid'            => 'callerid_options',
        'dialoutprefix'      => 'dialout_prefix',
        'continue'           => 'continue_if_busy'
    );

    protected $defaults = array(
        'technology' => 'pjsip',
        'callerid_options' => 'off',
        'user_context' => 'notneeded'
    );

    protected $transforms = array(
        'continue_if_busy'    => 'yesno',
        'disabled'            => 'yesno',
    );

    protected $presentationTransforms = array(
        'continue_if_busy'    => 'presentation_yesno',
        'disabled'            => 'presentation_yesno',
    );

    function __construct($f3, $ami_connect=0, $sql_mapper=1) {
        parent::__construct($f3,1,1);
    }

    public function get($f3, $from_child=0) {

        $db = $f3->get('DB');
        $ami = $f3->get('AMI');

        $original_results = parent::get($f3,1);
        if(!is_array($original_results)) {
            $original_results = array();
        }

        $astdb = array();
        if($ami) {
            $res = $ami->DatabaseShow('TRUNK');
            if(is_array($res)) {
                foreach($res as $key=>$val) {
                    $partes = preg_split("/\//",$key);
                    if(!isset($partes[2]) || !isset($partes[3])) {
                        continue;
                    }
                    $astdb[$partes[3]][$partes[2]]=$val;
                }
            }
        }

        foreach($original_results as $idx=>$data) {
            $trunkid = $data['id'];
            if(isset($astdb['dialopts'][$trunkid])) {
                $original_results[$idx]['dial_options']=$astdb['dialopts'][$trunkid];
            } else {
                $original_results[$idx]['dial_options']='';
            }

            $query = "SELECT match_pattern_prefix,match_pattern_pass,prepend_digits,seq FROM trunk_dialpatterns WHERE trunkid=?";
            $rows = $db->exec($query,array($trunkid));
            if(!is_array($rows)) { $rows = array(); }
            foreach($rows as $idx2=>$datapattern) {
                foreach($datapattern as $key=>$val) {
                    $finalkey = isset($this->field_map[$key])?$this->field_map[$key]:$key;
                    unset($rows[$idx2][$key]);
                    $rows[$idx2][$finalkey]=$val;
                }
                unset($rows[$idx2]['trunkid']);
            }
            $original_results[$idx]['patterns']=count($rows)>0?$rows:array();

            $tech = isset($data['technology']) ? strtolower((string)$data['technology']) : '';
            if(in_array($tech, $this->peer_technologies, true)) {
                $peer = array();
                $user = array();
                $register = '';
                if (!in_array($tech, $this->peer_technologies, true)) {
                    continue;
                }
                $techTable = $this->peerTechTable($tech);
                if ($techTable === false) {
                    continue;
                }
                $query = "SELECT * FROM `".$techTable."` WHERE id LIKE ?";
                $detrows = $this->db->exec($query, array('tr%-'.$trunkid));
                if(!is_array($detrows)) { $detrows = array(); }
                foreach($detrows as $row) {
                    if(preg_match("/^tr-peer/",$row['id'])) {
                        $peer[$row['keyword']]=$row['data'];
                    } else if (preg_match("/^tr-user/",$row['id'])) {
                        $user[$row['keyword']]=$row['data'];
                    } else if (preg_match("/^tr-reg/",$row['id'])) {
                        $register = $row['data'];
                    }
                }
                unset($peer['account']);
                unset($user['account']);
                $original_results[$idx]['peer']=$peer;
                $original_results[$idx]['user']=$user;
                $original_results[$idx]['register']=($register<>'') ? $register : "";
            } else if ($tech === 'pjsip') {
                $original_results[$idx]['pjsip'] = $this->load_pjsip_config($db, $trunkid);
                $original_results[$idx]['register'] = $this->load_pjsip_register_string($db, $trunkid);
            }

        }

        if(is_array($from_child)) {
            $this->outputSuccess($original_results);
        } else {
            return $original_results;
        }

    }

    public function post($f3, $from_child=0) {

        $db = $f3->get('DB');
        $ami = $f3->get('AMI');
        $errors = array();

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $this->check_required_fields($f3,$input);
        $this->normalize_technology($input);
        $this->assert_supported_technology($input);
        $this->normalize_pjsip_input($input);

        $this->prepare_pjsip($input);
        $forced_id = 0;
        if(isset($input['trunkid'])) {
            $forced_id = intval($input['trunkid']);
        } elseif(isset($input['id'])) {
            $forced_id = intval($input['id']);
        }

        $this->assert_unique_channel($f3, $input, null);
        if($forced_id > 0) {
            $existing = $db->exec("SELECT trunkid FROM trunks WHERE trunkid=?", array($forced_id));
            if(is_array($existing) && count($existing) > 0) {
                $errors[]=array('status'=>'409','source'=>'trunkid','detail'=>'Trunk id already exists');
                $this->dieWithErrors($errors);
            }
        }

        $trunkid = 0;
        $db->begin();
        try {
            if($forced_id > 0) {
                $trunkid = $forced_id;
            } else {
                $trunkid = $this->allocate_trunk_id($db);
            }

            $row = $this->build_trunk_row($input, $trunkid);
            $fields = array_keys($row);
            $marks = array_fill(0, count($fields), '?');
            $query = "INSERT INTO trunks (`".implode("`,`",$fields)."`) VALUES (".implode(",",$marks).")";
            $db->exec($query, array_values($row));

            if(isset($input['patterns'])) {
                $this->insert_patterns($f3,$input,$trunkid);
            }

            $this->insert_tech_details($f3,$input,$trunkid);
            $db->commit();
        } catch(\PDOException $e) {
            $db->rollback();
            error_log('PBX trunk database failure: SQLSTATE '. $e->getCode());
            $errors[]=array('status'=>'500','detail'=>'Trunk database operation failed');
            $this->dieWithErrors($errors);
        } catch(\Exception $e) {
            $db->rollback();
            error_log('PBX trunk operation failure: '.get_class($e));
            $errors[]=array('status'=>'500','detail'=>'Trunk operation failed');
            $this->dieWithErrors($errors);
        }

        $this->write_dial_options($ami, $trunkid, $input, true);
        $this->applyAndVerify($ami, $input, $trunkid, isset($input['channel_name']) ? $input['channel_name'] : '', isset($input['technology']) ? $input['technology'] : 'pjsip');

        $verified = $this->fetch_trunk_row($db, $trunkid);
        if($verified === null) {
            $errors[]=array('status'=>'500','detail'=>'Trunk was written but could not be verified');
            $this->dieWithErrors($errors);
        }

        $loc = $f3->get('REALM');
        header("Location: $loc/".$trunkid, true, 201);
        header('Content-Type: application/json;charset=utf-8');
        $final = array(
            'status' => 'success',
            'results' => array(
                array(
                    'id' => (string)$trunkid,
                    'name' => isset($verified['name']) ? (string)$verified['name'] : '',
                    'technology' => isset($verified['tech']) ? (string)$verified['tech'] : '',
                    'channel_name' => isset($verified['channelid']) ? (string)$verified['channelid'] : '',
                )
            )
        );
        echo json_encode($final);
        die();
    }

    public function put($f3,$from_child) {

        $db = $f3->get('DB');
        $ami = $f3->get('AMI');
        $errors = array();

        $trunkid = $f3->get('PARAMS.id');
        if($trunkid==='' || $trunkid===null) {
            $errors[]=array('status'=>'405','detail'=>'Unable to update. Missing record id');
            $this->dieWithErrors($errors);
        }

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $this->check_required_fields($f3,$input);
        $current = $this->fetch_trunk_row($db, $trunkid);
        if($current === null) {
            $errors[]=array('status'=>'404','detail'=>'Could not find a record to update');
            $this->dieWithErrors($errors);
        }

        if(!isset($input['technology']) || $input['technology']==='') {
            $input['technology'] = $current['tech'];
        }
        $this->normalize_technology($input);
        if ($input['technology'] !== $current['tech']) {
            $this->dieWithErrors(array(array('status'=>'422','source'=>'technology','detail'=>'Changing trunk technology is not supported')));
        }
        $this->assert_supported_technology($input);
        $this->normalize_pjsip_input($input);
        if (!array_key_exists('disabled', $input)) {
            $input['disabled'] = $current['disabled'];
        }
        if ($input['technology'] === 'pjsip') {
            $existing = $this->load_pjsip_config($db, $trunkid);
            if (isset($input['pjsip']['secret']) && $input['pjsip']['secret'] === '') {
                unset($input['pjsip']['secret']);
            }
            $input['pjsip'] = array_replace($existing, $input['pjsip']);
        }
        $this->assert_unique_channel($f3, $input, $trunkid);

        $this->prepare_pjsip($input);
        $previous_dialopts = $this->read_dial_options($ami, $trunkid);

        $db->begin();
        try {
            $this->update_trunk_row($db, $trunkid, $input, $current);

            if(array_key_exists('patterns', $input)) {
                $this->insert_patterns($f3,$input,$trunkid);
            }

            $this->insert_tech_details($f3,$input,$trunkid);
            $db->commit();
        } catch(\PDOException $e) {
            $db->rollback();
            error_log('PBX trunk database failure: SQLSTATE '. $e->getCode());
            $errors[]=array('status'=>'500','detail'=>'Trunk database operation failed');
            $this->dieWithErrors($errors);
        } catch(\Exception $e) {
            $db->rollback();
            error_log('PBX trunk operation failure: '.get_class($e));
            $errors[]=array('status'=>'500','detail'=>'Trunk operation failed');
            $this->dieWithErrors($errors);
        }

        if(array_key_exists('dial_options', $input)) {
            $this->write_dial_options($ami, $trunkid, $input, true);
        }

        $channel = isset($input['channel_name']) ? $input['channel_name'] : $current['channelid'];
        $tech = isset($input['technology']) ? $input['technology'] : $current['tech'];
        $this->applyAndVerify($ami, $input, $trunkid, $channel, $tech);

        $verified = $this->fetch_trunk_row($db, $trunkid);
        if($verified === null) {
            if($previous_dialopts !== null) {
                $this->restore_dial_options($ami, $trunkid, $previous_dialopts);
            }
            $errors[]=array('status'=>'500','detail'=>'Trunk update could not be verified');
            $this->dieWithErrors($errors);
        }
    }

    public function delete($f3,$from_child) {

        $errors = array();
        $db = $f3->get('DB');
        $ami = $f3->get('AMI');

        $input = $this->parseInputData($f3);
        if(!is_array($input)) {
            $input = array();
        }

        $allids = $f3->get('PARAMS.id');
        if($allids==='' || $allids===null) {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }

        $arrids  = preg_split("/,/",$allids);
        $meta = array();
        $dialopts_backup = array();

        foreach($arrids as $trunkid) {
            $trunkid = trim((string)$trunkid);
            if($trunkid==='') {
                continue;
            }

            $row = $this->fetch_trunk_row($db, $trunkid);
            if($row === null) {
                $errors[]=array('status'=>'404','detail'=>'Could not find a record to delete','source'=>'id');
                $this->dieWithErrors($errors);
            }

            $refs = $db->exec("SELECT route_id FROM outbound_route_trunks WHERE trunk_id=? LIMIT 1", array($trunkid));
            if(is_array($refs) && count($refs) > 0) {
                $errors[]=array(
                    'status'=>'409',
                    'source'=>'id',
                    'detail'=>'Trunk is referenced by an outbound route and cannot be deleted'
                );
                $this->dieWithErrors($errors);
            }

            $meta[$trunkid] = isset($row['tech']) ? strtolower((string)$row['tech']) : '';
            $dialopts_backup[$trunkid] = $this->read_dial_options($ami, $trunkid);
        }

        if(count($meta)===0) {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }

        $db->begin();
        try {
            foreach($meta as $trunkid => $tech) {
                $db->exec("DELETE FROM trunk_dialpatterns WHERE trunkid=?", array($trunkid));
                $this->delete_tech_details($db, $trunkid, $tech);
                $db->exec("DELETE FROM trunks WHERE trunkid=?", array($trunkid));
            }
            $db->commit();
        } catch(\PDOException $e) {
            $db->rollback();
            error_log('PBX trunk database failure: SQLSTATE '. $e->getCode());
            $errors[]=array('status'=>'500','detail'=>'Trunk database operation failed');
            $this->dieWithErrors($errors);
        } catch(\Exception $e) {
            $db->rollback();
            error_log('PBX trunk operation failure: '.get_class($e));
            $errors[]=array('status'=>'500','detail'=>'Trunk operation failed');
            $this->dieWithErrors($errors);
        }

        foreach(array_keys($meta) as $trunkid) {
            if($ami) {
                $ami->DatabaseDel("TRUNK/$trunkid", 'dialopts');
            }
        }

        $this->applyChanges($input);

        foreach(array_keys($meta) as $trunkid) {
            if($this->fetch_trunk_row($db, $trunkid) !== null) {
                $errors[]=array('status'=>'500','detail'=>'Trunk delete could not be verified');
                $this->dieWithErrors($errors);
            }
        }
    }

    public function getDestinations($f3) {
        $ret = array();
        if($this->provides_destinations == true) {
            $res = $this->get($f3,1);
            $entity = ($this->category<>'')?$this->category:get_class($this);
            foreach($res as $key=>$val) {
                $ext = ($this->extension_field<>'')?$val['extension']:$val['id'];
                $ret[$entity][]=array('name'=>$val['name'].' ('.$val['technology'].')', 'destination'=>$this->context.','.$ext.',1');
            }
        }
        return $ret;
    }

    private function applyAndVerify($ami, $input, $trunkid, $channel_name, $technology) {
        $this->applyChanges($input);

        $disabled = isset($input['disabled']) ? $this->yesno($input['disabled']) : 'off';
        if($disabled === 'on') {
            return;
        }

        if(!$ami || $channel_name==='') {
            return;
        }

        $safe_channel = preg_replace('/[^A-Za-z0-9_\.\-]/', '', (string)$channel_name);
        if($safe_channel === '') {
            return;
        }

        $tech = strtolower((string)$technology);
        if($tech === 'pjsip') {
            $response = $ami->Command('pjsip show endpoint '.$safe_channel);
            $data = '';
            if(is_array($response) && isset($response['data'])) {
                $data = (string)$response['data'];
            }
            if($data !== '' && (stripos($data, 'Unable to retrieve') !== false || stripos($data, 'not found') !== false)) {
                $errors=array(array(
                    'status'=>'500',
                    'detail'=>'Configuration was applied but the PJSIP endpoint is not available in Asterisk'
                ));
                $this->dieWithErrors($errors);
            }
        } else if ($tech === 'sip') {
            $response = $ami->Command('sip show peer '.$safe_channel);
            $data = '';
            if(is_array($response) && isset($response['data'])) {
                $data = (string)$response['data'];
            }
            if($data !== '' && stripos($data, 'not found') !== false) {
                $errors=array(array(
                    'status'=>'500',
                    'detail'=>'Configuration was applied but the SIP peer is not available in Asterisk'
                ));
                $this->dieWithErrors($errors);
            }
        }
    }

    private function allocate_trunk_id($db) {
        $rows = $db->exec("SELECT trunkid FROM trunks ORDER BY CAST(trunkid AS UNSIGNED)");
        if(!is_array($rows)) {
            $rows = array();
        }
        $used = array();
        foreach($rows as $row) {
            $used[(int)$row['trunkid']] = true;
        }
        $trunkid = 1;
        while(isset($used[$trunkid])) {
            $trunkid++;
        }
        return $trunkid;
    }

    private function build_trunk_row($input, $trunkid) {
        $tech = isset($input['technology']) ? strtolower((string)$input['technology']) : 'pjsip';
        $channel = isset($input['channel_name']) ? (string)$input['channel_name'] : '';
        $name = isset($input['name']) ? trim((string)$input['name']) : '';
        if($name==='') {
            $name = $channel;
        }

        $usercontext = 'notneeded';
        if(isset($input['user_context']) && $input['user_context']!=='') {
            $usercontext = (string)$input['user_context'];
        } else if ($tech === 'pjsip') {
            $usercontext = '';
        }

        $row = array(
            'trunkid' => $trunkid,
            'tech' => $tech,
            'channelid' => $channel,
            'name' => $name,
            'outcid' => isset($input['outbound_callerid']) ? (string)$input['outbound_callerid'] : '',
            'keepcid' => isset($input['callerid_options']) ? (string)$input['callerid_options'] : 'off',
            'maxchans' => isset($input['maximum_channels']) ? (string)$input['maximum_channels'] : '',
            'failscript' => isset($input['failscript']) ? (string)$input['failscript'] : '',
            'dialoutprefix' => isset($input['dialout_prefix']) ? (string)$input['dialout_prefix'] : '',
            'usercontext' => $usercontext,
            'provider' => isset($input['provider']) ? (string)$input['provider'] : '',
            'disabled' => $this->yesno(isset($input['disabled']) ? $input['disabled'] : 'no'),
            'continue' => $this->yesno(isset($input['continue_if_busy']) ? $input['continue_if_busy'] : 'no'),
        );

        return $row;
    }

    private function update_trunk_row($db, $trunkid, $input, $current) {
        $tech = isset($input['technology']) ? strtolower((string)$input['technology']) : strtolower((string)$current['tech']);
        $channel = isset($input['channel_name']) ? (string)$input['channel_name'] : (string)$current['channelid'];
        $name = array_key_exists('name', $input) ? trim((string)$input['name']) : (string)$current['name'];
        if($name==='') {
            $name = $channel;
        }

        $outcid = array_key_exists('outbound_callerid', $input)
            ? (string)$input['outbound_callerid']
            : (isset($current['outcid']) ? (string)$current['outcid'] : '');
        $keepcid = array_key_exists('callerid_options', $input)
            ? (string)$input['callerid_options']
            : (isset($current['keepcid']) ? (string)$current['keepcid'] : 'off');
        $maxchans = array_key_exists('maximum_channels', $input)
            ? (string)$input['maximum_channels']
            : (isset($current['maxchans']) ? (string)$current['maxchans'] : '');
        $dialoutprefix = array_key_exists('dialout_prefix', $input)
            ? (string)$input['dialout_prefix']
            : (isset($current['dialoutprefix']) ? (string)$current['dialoutprefix'] : '');
        $usercontext = array_key_exists('user_context', $input)
            ? (string)$input['user_context']
            : (isset($current['usercontext']) ? (string)$current['usercontext'] : ($tech==='pjsip' ? '' : 'notneeded'));
        $provider = array_key_exists('provider', $input)
            ? (string)$input['provider']
            : (isset($current['provider']) ? (string)$current['provider'] : '');
        $failscript = array_key_exists('failscript', $input)
            ? (string)$input['failscript']
            : (isset($current['failscript']) ? (string)$current['failscript'] : '');
        $disabled = array_key_exists('disabled', $input)
            ? $this->yesno($input['disabled'])
            : (isset($current['disabled']) ? (string)$current['disabled'] : 'off');
        $continue = array_key_exists('continue_if_busy', $input)
            ? $this->yesno($input['continue_if_busy'])
            : (isset($current['continue']) ? (string)$current['continue'] : 'off');

        $query = "UPDATE trunks SET tech=?, channelid=?, name=?, outcid=?, keepcid=?, maxchans=?, failscript=?, dialoutprefix=?, usercontext=?, provider=?, disabled=?, `continue`=? WHERE trunkid=?";
        $db->exec($query, array(
            $tech,
            $channel,
            $name,
            $outcid,
            $keepcid,
            $maxchans,
            $failscript,
            $dialoutprefix,
            $usercontext,
            $provider,
            $disabled,
            $continue,
            $trunkid
        ));
    }

    private function fetch_trunk_row($db, $trunkid) {
        $rows = $db->exec("SELECT * FROM trunks WHERE trunkid=?", array($trunkid));
        if(!is_array($rows) || count($rows)===0) {
            return null;
        }
        return $rows[0];
    }

    private function read_dial_options($ami, $trunkid) {
        if(!$ami) {
            return null;
        }
        $res = $ami->DatabaseShow('TRUNK');
        if(!is_array($res)) {
            return '';
        }
        foreach($res as $key=>$val) {
            $partes = preg_split("/\//",$key);
            if(isset($partes[2], $partes[3]) && $partes[2]===(string)$trunkid && $partes[3]==='dialopts') {
                return (string)$val;
            }
            if(isset($partes[3], $partes[2]) && $partes[3]===(string)$trunkid && $partes[2]==='dialopts') {
                return (string)$val;
            }
        }
        return '';
    }

    private function write_dial_options($ami, $trunkid, $input, $replace_missing=false) {
        if(!$ami) {
            return;
        }
        if(!array_key_exists('dial_options', $input)) {
            return;
        }
        $ami->DatabaseDel("TRUNK/$trunkid", 'dialopts');
        $value = (string)$input['dial_options'];
        if($value !== '' || $replace_missing) {
            if($value !== '') {
                $ami->DatabasePut("TRUNK/$trunkid", 'dialopts', $value);
            }
        }
    }

    private function restore_dial_options($ami, $trunkid, $previous) {
        if(!$ami) {
            return;
        }
        $ami->DatabaseDel("TRUNK/$trunkid", 'dialopts');
        if($previous !== null && $previous !== '') {
            $ami->DatabasePut("TRUNK/$trunkid", 'dialopts', (string)$previous);
        }
    }

    private function insert_tech_details($f3,$input,$trunkid) {
        $tech = isset($input['technology']) ? strtolower((string)$input['technology']) : '';
        if($tech === 'pjsip') {
            $this->insert_pjsip($f3, $input, $trunkid);
            return;
        }
        $this->insert_user_peer($f3,$input,$trunkid);
    }

    private function delete_tech_details($db, $trunkid, $tech) {
        $tech = strtolower((string)$tech);
        $techTable = $this->peerTechTable($tech);
        if($techTable !== false) {
            $db->exec("DELETE FROM `".$techTable."` WHERE id = ?",array("tr-user-$trunkid"));
            $db->exec("DELETE FROM `".$techTable."` WHERE id = ?",array("tr-peer-$trunkid"));
            $db->exec("DELETE FROM `".$techTable."` WHERE id = ?",array("tr-reg-$trunkid"));
            return;
        }
        if($tech === 'pjsip') {
            $db->exec("DELETE FROM sip WHERE id = ?", array("pjsip-$trunkid"));
            $db->exec("DELETE FROM sip WHERE id = ?", array("tr-reg-$trunkid"));
        }
    }

    private function load_pjsip_config($db, $trunkid) {
        $rows = $db->exec("SELECT keyword,data FROM sip WHERE id=? ORDER BY flags, keyword DESC", array('pjsip-'.$trunkid));
        if(!is_array($rows)) {
            $rows = array();
        }
        $config = array();
        foreach($rows as $row) {
            if($row['keyword'] === 'account') {
                continue;
            }
            $config[$row['keyword']] = $row['data'];
        }
        return $config;
    }

    private function load_pjsip_register_string($db, $trunkid) {
        $rows = $db->exec("SELECT data FROM sip WHERE id=? AND keyword='register' LIMIT 1", array('tr-reg-'.$trunkid));
        if(is_array($rows) && count($rows)>0) {
            return (string)$rows[0]['data'];
        }
        return '';
    }

    private function prepare_pjsip(&$input) {
        if ($input['technology'] !== 'pjsip') { return; }
        $config = $input['pjsip'];
        foreach($this->pjsip_defaults as $key=>$val) {
            if(!array_key_exists($key, $config) || $config[$key]===null || $config[$key]==='') {
                if($key === 'codecs' || $key === 'authentication' || $key === 'registration' || $key === 'context' || $key === 'transport') {
                    $config[$key] = $val;
                } else if(!array_key_exists($key, $config)) {
                    $config[$key] = $val;
                }
            }
        }

        $auth = isset($config['authentication']) ? strtolower(trim((string)$config['authentication'])) : 'outbound';
        $regmode = isset($config['registration']) ? strtolower(trim((string)$config['registration'])) : 'send';
        if(!in_array($auth, array('outbound','inbound','both','none'), true)) {
            $errors=array(array('status'=>'422','source'=>'pjsip.authentication','detail'=>'Invalid authentication mode'));
            $this->dieWithErrors($errors);
        }
        if(!in_array($regmode, array('send','receive','none'), true)) {
            $errors=array(array('status'=>'422','source'=>'pjsip.registration','detail'=>'Invalid registration mode'));
            $this->dieWithErrors($errors);
        }
        $config['authentication'] = $auth;
        $config['registration'] = $regmode;

        if(($auth === 'none' || $regmode === 'none') && (!isset($config['server']) || trim((string)$config['server'])==='')) {
            if(!isset($config['match']) || trim((string)$config['match'])==='') {
                $errors=array(array(
                    'status'=>'422',
                    'source'=>'pjsip.server',
                    'detail'=>'server or match is required for IP-based or non-registering PJSIP trunks'
                ));
                $this->dieWithErrors($errors);
            }
        }

        if(($auth === 'outbound' || $auth === 'both' || $regmode === 'send') && (!isset($config['server']) || trim((string)$config['server'])==='')) {
            $errors=array(array('status'=>'422','source'=>'pjsip.server','detail'=>'server is required for outbound authentication or send registration'));
            $this->dieWithErrors($errors);
        }

        foreach ($config as $key => $value) {
            if (strlen($key) > 30 || strlen((string)$value) > 255 || preg_match('/[\r\n\x00]/', (string)$value)) {
                $this->dieWithErrors(array(array('status'=>'422','source'=>'pjsip.'.$key,'detail'=>'Invalid configuration value or length')));
            }
        }
        if (!ctype_digit((string)$config['port']) || (int)$config['port'] < 1 || (int)$config['port'] > 65535) {
            $this->dieWithErrors(array(array('status'=>'422','source'=>'pjsip.port','detail'=>'Invalid port')));
        }
        if ($auth !== 'none' || $regmode === 'send') {
            if (empty($config['username']) || !isset($config['secret']) || $config['secret'] === '') {
                $this->dieWithErrors(array(array('status'=>'422','source'=>'pjsip','detail'=>'Authentication requires username and secret')));
            }
        }
        if ($regmode === 'send' && strlen($config['username'].':'.$config['secret'].'@'.$config['server'].':'.$config['port']) > 255) {
            $this->dieWithErrors(array(array('status'=>'422','source'=>'pjsip','detail'=>'Registration value exceeds database limit')));
        }
        $input['pjsip'] = $config;
    }

    private function insert_pjsip($f3, $input, $trunkid) {
        $db = $f3->get('DB');
        $channel = isset($input['channel_name']) ? (string)$input['channel_name'] : '';
        $config = isset($input['pjsip']) && is_array($input['pjsip']) ? $input['pjsip'] : array();

        $auth = $config['authentication'];
        $regmode = $config['registration'];

        $tid = 'pjsip-'.intval($trunkid);
        $disable_flag = 0;
        if(isset($input['disabled']) && $this->yesno($input['disabled'])==='on') {
            $disable_flag = 1;
        }

        $db->exec("DELETE FROM sip WHERE id=?", array($tid));
        $db->exec("INSERT INTO sip (id,keyword,data,flags) VALUES (?,?,?,?)", array($tid, 'account', $channel, $disable_flag==1?1:2));

        $seq = 3;
        foreach(array_unique(array_merge($this->pjsip_keys, array_keys($config))) as $key) {
            if(!array_key_exists($key, $config)) {
                continue;
            }
            $val = $config[$key];
            if($val === null) {
                continue;
            }
            $flags = ($disable_flag == 1) ? 1 : $seq;
            $db->exec(
                "INSERT INTO sip (id,keyword,data,flags) VALUES (?,?,?,?)",
                array($tid, $key, (string)$val, $flags)
            );
            if($disable_flag != 1) {
                $seq++;
            }
        }

        $db->exec("DELETE FROM sip WHERE id=?", array('tr-reg-'.intval($trunkid)));
        if($regmode === 'send') {
            $pjuser = isset($config['username']) ? (string)$config['username'] : '';
            $pjsecret = isset($config['secret']) ? (string)$config['secret'] : '';
            $pjserver = isset($config['server']) ? (string)$config['server'] : '';
            $pjport = isset($config['port']) ? (string)$config['port'] : '';
            $register_string = $pjuser.':'.$pjsecret.'@'.$pjserver;
            if($pjport !== '') {
                $register_string .= ':'.$pjport;
            }
            $db->exec(
                "INSERT INTO sip (id,keyword,data,flags) VALUES (?,?,?,?)",
                array('tr-reg-'.intval($trunkid), 'register', $register_string, $disable_flag)
            );
        }
    }

    private function insert_user_peer($f3,$input,$trunkid) {

        $db = $f3->get('DB');

        if(!isset($input['technology']) || $input['technology']==='') {
             $rows = $this->db->exec("SELECT tech FROM trunks WHERE trunkid=?",array($trunkid));
             if(!is_array($rows) || count($rows)===0) {
                 return;
             }
             $input['technology']=$rows[0]['tech'];
        }

        $tech = strtolower((string)$input['technology']);
        $techTable = $this->peerTechTable($tech);
        if($techTable === false) { return; }

        if(!isset($input['channel_name']) || $input['channel_name']==='') {
            $rows = $this->db->exec("SELECT channelid FROM trunks WHERE trunkid=?",array($trunkid));
            $input['channel_name'] = (is_array($rows) && count($rows)>0) ? $rows[0]['channelid'] : '';
        }

        if(array_key_exists('user', $input)) {
            $tid = "tr-user-".intval($trunkid);
            $pid = $input['channel_name'];
            $db->exec("DELETE FROM `".$techTable."` WHERE id=?",array($tid));
            if(is_array($input['user'])) {
                $db->exec("INSERT INTO `".$techTable."` (id,keyword,data) VALUES (?,?,?)",array($tid,'account',$pid));
                foreach($input['user'] as $key=>$val) {
                    if($key=='account') continue;
                    $query = "INSERT INTO `".$techTable."` (id,keyword,data) VALUES (?,?,?)";
                    $db->exec($query,array($tid,$key,$val));
                }
            }
        }

        if(array_key_exists('peer', $input)) {
            $tid = "tr-peer-".intval($trunkid);
            $pid = $input['channel_name'];
            $db->exec("DELETE FROM `".$techTable."` WHERE id=?",array($tid));
            if(is_array($input['peer'])) {
                $db->exec("INSERT INTO `".$techTable."` (id,keyword,data) VALUES (?,?,?)",array($tid,'account',$pid));
                foreach($input['peer'] as $key=>$val) {
                    if($key=='account') continue;
                    $query = "INSERT INTO `".$techTable."` (id,keyword,data) VALUES (?,?,?)";
                    $db->exec($query,array($tid,$key,$val));
                }
            }
        }

        if(array_key_exists('register', $input)) {
            $tid = "tr-reg-".intval($trunkid);
            $db->exec("DELETE FROM `".$techTable."` WHERE id=?",array($tid));
            if($input['register']<>'') {
                $db->exec("INSERT INTO `".$techTable."` (id,keyword,data) VALUES (?,?,?)",array($tid,'register',$input['register']));
            }
        }

    }

    private function insert_patterns($f3,$input,$trunkid) {

        $db = $f3->get('DB');

        $defaults = array (
           'match_pattern_prefix' => '',
           'match_pattern_pass' => '',
           'prepend_digits' => '',
           'seq' =>  -1
        );

        $query = "DELETE FROM trunk_dialpatterns WHERE trunkid=?";
        $db->exec($query,array($trunkid));

        if(!isset($input['patterns']) || !is_array($input['patterns']) || count($input['patterns'])===0) {
            return;
        }

        $cnt=1;
        foreach($input['patterns'] as $idx=>$data) {
            if(!is_array($data)) {
                continue;
            }

            $fields = array();
            $vals   = array();
            $marks  = array();

            $fields[] = 'trunkid';
            $vals[]   = $trunkid;
            $marks[]  = '?';
            foreach($defaults as $key=>$val) {
                $final_key = isset($this->field_map[$key])?$this->field_map[$key]:$key;
                $final_val = isset($data[$final_key])?$data[$final_key]:$val;

                if($key=='seq') { $final_val=$cnt; }
                $fields[] = $key;
                $marks[]  = '?';
                $vals[]   = $final_val;

            }
            $query = "INSERT INTO trunk_dialpatterns (`".implode("`,`",$fields)."`) VALUES (".implode(",",$marks).")";
            $db->exec($query,$vals);
            $cnt++;
        }
    }

    private function check_required_fields($f3,$input) {

        $errors = array();

        if(!isset($input['channel_name']) || trim((string)$input['channel_name'])==='') {
            $errors[]=array('status'=>'422','source'=>'channel_name','detail'=>'Required field missing');
        }

        if(isset($input['patterns']) && is_array($input['patterns']) && count($input['patterns'])>0) {
            $fields = array('prepend_digits');
            foreach($input['patterns'] as $idx=>$element) {
                if(!is_array($element)) {
                    continue;
                }
                foreach($fields as $field) {
                    if(isset($input['patterns'][$idx][$field])) {
                        $without_digits = preg_replace("/[^0-9]/", "", $input['patterns'][$idx][$field]);
                        if($input['patterns'][$idx][$field]<>$without_digits) {
                            $errors[]=array('status'=>'422','source'=>'patterns.'.$field,'detail'=>'Incorrect format. Only digits allowed');
                        }
                    }
                }
            }
            $fields = array('match_pattern_pass', 'match_pattern_prefix');
            foreach($input['patterns'] as $idx=>$element) {
                if(!is_array($element)) {
                    continue;
                }
                foreach($fields as $field) {
                    if(isset($input['patterns'][$idx][$field])) {
                        $without_digits = preg_replace('/[^0-9XZN\\]\\[\\.]/i', '', $input['patterns'][$idx][$field]);
                        if($input['patterns'][$idx][$field]<>$without_digits) {
                            $errors[]=array('status'=>'422','source'=>'patterns.'.$field,'detail'=>'Incorrect format.');
                        }
                    }
                }
            }
        }
        foreach (array('name'=>50,'channel_name'=>255,'outbound_callerid'=>40,'callerid_options'=>4,'maximum_channels'=>6,'dialout_prefix'=>255,'user_context'=>255,'provider'=>40,'failscript'=>255) as $field=>$limit) {
            if (isset($input[$field]) && (!is_scalar($input[$field]) || strlen((string)$input[$field]) > $limit || preg_match('/[\r\n\x00]/', (string)$input[$field]))) {
                $errors[]=array('status'=>'422','source'=>$field,'detail'=>'Invalid value or length');
            }
        }
        if(count($errors)>0) {
            $this->dieWithErrors($errors);
        }
    }

    private function assert_unique_channel($f3, $input, $ignore_id) {
        $errors = array();
        $db = $f3->get('DB');
        $channel = isset($input['channel_name']) ? trim((string)$input['channel_name']) : '';
        if($channel==='') {
            return;
        }

        if($ignore_id === null || $ignore_id === '') {
            $rows = $db->exec("SELECT trunkid FROM trunks WHERE channelid=? LIMIT 1", array($channel));
        } else {
            $rows = $db->exec("SELECT trunkid FROM trunks WHERE channelid=? AND trunkid<>? LIMIT 1", array($channel, $ignore_id));
        }

        if(is_array($rows) && count($rows) > 0) {
            $errors[]=array('status'=>'409','source'=>'channel_name','detail'=>'Channel name already exists');
            $this->dieWithErrors($errors);
        }
    }

    private function normalize_technology(&$input) {
        if(!isset($input['technology']) || $input['technology']==='') {
            $input['technology'] = 'pjsip';
        }
        $input['technology'] = strtolower(trim((string)$input['technology']));
        if($input['technology'] === 'iax2') {
            $input['technology'] = 'iax';
        }
    }

    private function normalize_pjsip_input(&$input) {
        if(!isset($input['technology']) || strtolower((string)$input['technology']) !== 'pjsip') {
            return;
        }

        if(!isset($input['pjsip']) || !is_array($input['pjsip'])) {
            $input['pjsip'] = array();
        }

        if(isset($input['host']) && (!isset($input['pjsip']['server']) || $input['pjsip']['server']==='')) {
            $input['pjsip']['server'] = $input['host'];
        }
        if(isset($input['username']) && (!isset($input['pjsip']['username']) || $input['pjsip']['username']==='')) {
            $input['pjsip']['username'] = $input['username'];
        }
        if(isset($input['password']) && (!isset($input['pjsip']['secret']) || $input['pjsip']['secret']==='')) {
            $input['pjsip']['secret'] = $input['password'];
        }
        if(isset($input['context']) && (!isset($input['pjsip']['context']) || $input['pjsip']['context']==='')) {
            $input['pjsip']['context'] = $input['context'];
        }

        $clean = array();
        foreach($input['pjsip'] as $key=>$val) {
            $key = strtolower(trim((string)$key));
            $key = preg_replace('/^pjsip_/', '', $key);
            if(!in_array($key, $this->pjsip_keys, true)) {
                continue;
            }
            if (!is_scalar($val) && $val !== null) {
                $this->dieWithErrors(array(array('status'=>'422','source'=>'pjsip.'.$key,'detail'=>'Expected scalar value')));
            }
            if ($val === null) { continue; }
            $clean[$key] = is_bool($val) ? ($val ? 'yes' : 'no') : (string)$val;
        }
        $input['pjsip'] = $clean;
    }

    private function assert_supported_technology($input) {
        $errors = array();
        $tech = isset($input['technology']) ? strtolower(trim((string)$input['technology'])) : 'pjsip';
        $allowed = array('sip','iax','pjsip','dahdi','custom');
        if(!in_array($tech, $allowed, true)) {
            $errors[]=array('status'=>'422','source'=>'technology','detail'=>'Unsupported trunk technology');
            $this->dieWithErrors($errors);
        }

        $needs_peer = isset($input['peer']) || isset($input['user']) || (isset($input['register']) && $tech !== 'pjsip');
        if($needs_peer && !in_array($tech, $this->peer_technologies, true)) {
            $errors[]=array(
                'status'=>'422',
                'source'=>'technology',
                'detail'=>'Peer and user settings are only supported for sip and iax trunks'
            );
            $this->dieWithErrors($errors);
        }

        if($tech === 'pjsip' && (isset($input['peer']) || isset($input['user']))) {
            $errors[]=array(
                'status'=>'422',
                'source'=>'pjsip',
                'detail'=>'PJSIP trunks use the pjsip object, not peer/user settings'
            );
            $this->dieWithErrors($errors);
        }
    }

    protected function yesno($data) {
        if($data===true || $data===1 || $data==='1' || $data==='yes' || $data==='on') {
            return 'on';
        }
        if($data===false || $data===0 || $data==='0' || $data==='no' || $data==='off') {
            return 'off';
        }
        if($data=='no' || $data=='off') { return 'off'; }
        return 'on';
    }

    protected function presentation_yesno($data) {
        if($data=='off') { return 'no'; } else { return 'yes'; }
    }

}
