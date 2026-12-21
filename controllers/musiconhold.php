<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
*/

class musiconhold extends rest {

    const MOH_BASE = '/var/lib/asterisk/moh';

    function __construct($f3, $ami_connect=0, $sql_mapper=1) {
        parent::__construct($f3,0,0);
    }

    public function get($f3, $from_child=0) {

        $paramid = $f3->get('PARAMS.id');
       
        $rows=$this->get_music();
        
        if($paramid<>'') {
            $oneitem = array();
            foreach($rows as $idx=>$data) {
                if($data['category']==$paramid) {
                    $oneitem=array($data); 
                    $this->outputSuccess($oneitem);
                }
            }
        }

        $this->outputSuccess($rows);
    }

    private function get_music($path=null) {
        if ($path === null) {
            $path = self::MOH_BASE;
        }
        $baseReal = realpath($path);
        $moh  = array();
        $moh['default']=array();

        $ignore = array('.','..','CVS');

        if ($baseReal !== false && is_dir($baseReal)){
            if ($handle = opendir($baseReal)){
                while (false !== ($file = readdir($handle))){
                    if ( !in_array($file,$ignore) && substr($file,0,1)<>'.' || $file=='.random') {
                        $child = realpath($baseReal . '/' . $file);
                        if ($child === false) {
                            continue;
                        }
                        if ($child !== $baseReal && strpos($child, $baseReal . DIRECTORY_SEPARATOR) !== 0 && strpos($child, $baseReal . '/') !== 0) {
                            continue;
                        }
                        if (is_dir($child)) {
                            $moh[$file] = array();
                            if ($handle2 = opendir($child)){
                                while (false !== ($file2 = readdir($handle2))){
                                    if ( !in_array($file2,$ignore) && substr($file2,0,1)<>'.' || $file2=='.random' ) {
                                        $nested = realpath($child . '/' . $file2);
                                        if ($nested === false) {
                                            continue;
                                        }
                                        if ($nested !== $baseReal && strpos($nested, $baseReal . DIRECTORY_SEPARATOR) !== 0 && strpos($nested, $baseReal . '/') !== 0) {
                                            continue;
                                        }
                                        if (!is_dir($nested)) {
                                            $moh[$file][]=$file2;
                                        }
                                    }
                                }
                                closedir($handle2);
                            }

                        } else {
                            $moh['default'][] = $file;
                        }
                    }
                }
                closedir($handle);
            }
        }

        $finalmoh=array();
        foreach($moh as $category=>$files) {
            asort($files);
            if(in_array('.random',$files)) {
                $files = array_diff($files,array('.random'));
                $finalmoh[]=array('name'=>$category,'category'=>$category,'files'=>array_values($files),'random'=>'yes');
            } else {
                $finalmoh[]=array('name'=>$category,'category'=>$category,'files'=>array_values($files),'random'=>'no');
            }
        }

        return $finalmoh;
    }

    private function categoryRelativeDir($category) {
        $safe = security::safeCategory($category);
        if ($safe === '') {
            return false;
        }
        if ($safe === 'default') {
            return '';
        }
        return $safe;
    }

    public function put($f3,$from_child) {

        $errors = array();

        $categoryParam = $f3->get('PARAMS.id');

        if($categoryParam=='') {
            $errors[]=array('status'=>'405','detail'=>'Unable to update. Missing record id');
            $this->dieWithErrors($errors);
        }

        $input = $this->parseInputData($f3);
        $rel = $this->categoryRelativeDir(isset($input['category']) ? $input['category'] : $categoryParam);
        if ($rel === false) {
            $errors[]=array('status'=>'422','source'=>'category','detail'=>'Invalid category');
            $this->dieWithErrors($errors);
        }

        $relative = ($rel === '') ? '.random' : $rel . '/.random';
        $file = security::resolveUnderBase(self::MOH_BASE, $relative);
        if ($file === false) {
            $errors[]=array('status'=>'422','detail'=>'Invalid music-on-hold path');
            $this->dieWithErrors($errors);
        }

        if(isset($input['random']) && $input['random']=='yes') {
            touch($file);
        } else {
            if (is_file($file)) {
                unlink($file);
            }
        }

        security::logEvent('config_mutation', array(
            'action' => 'moh_put',
            'category' => $rel === '' ? 'default' : $rel
        ));
    }

    public function post($f3,$from_child) {

        $errors = array();

        $loc = $f3->get('REALM');

        $files = $f3->get('FILES');

        if(is_array($files) && count($files)>0) {

            $recid = $this->handleUpload($f3);

            if($recid<>'') {
                header("Location: $loc/$recid", true, 201);
            } else {
                $errors[]=array('status'=>'500','detail'=>'Could not process uploaded file');
                $this->dieWithErrors($errors);
            }

        } else {

            $input = $this->parseInputData($f3);

            if(!isset($input['category'])) {
                $errors[]=array('status'=>'422','source'=>'category','detail'=>'Required field missing');
            }

            $rel = $this->categoryRelativeDir($input['category']);
            if ($rel === false || $rel === '') {
                $errors[]=array('status'=>'422','source'=>'category','detail'=>'Invalid category');
            }

            if(count($errors)>0) {
                $this->dieWithErrors($errors);
            }

            $dir = security::resolveUnderBase(self::MOH_BASE, $rel);
            // resolveUnderBase may fail for non-existent dirs; build safely under base.
            $baseReal = realpath(self::MOH_BASE);
            if ($baseReal === false) {
                $errors[]=array('status'=>'503','detail'=>'Music-on-hold base directory unavailable');
                $this->dieWithErrors($errors);
            }
            $dir = $baseReal . '/' . $rel;
            if(file_exists($dir)) {
                $errors[]=array('status'=>'409','detail'=>'Directory already exists');
                $this->dieWithErrors($errors);
            }

            $ret = mkdir($dir, 0750, false);

            if(!$ret) {
                $errors[]=array('status'=>'405','detail'=>'Could not create directory');
                $this->dieWithErrors($errors);
            }
   
            $file = $dir . '/.random';

            if(isset($input['random']) && $input['random']=='yes') {
                touch($file);
            }

            security::logEvent('config_mutation', array('action' => 'moh_create', 'category' => $rel));
            $this->applyChanges($input);

            header("Location: $loc/$rel", true, 201);
            die();

        }
        die();

    }

    private function handleUpload($f3) {
        $errors = array();
        $input  = $f3->get('POST');
        $FILES  = $f3->get('FILES');

        $data = array();
        if (isset($input['data'])) {
            $decoded = json_decode($input['data'], true);
            if (is_array($decoded)) {
                $data = $decoded;
            }
        }

        if(!isset($data['category'])) {
            $errors[]=array('status'=>'422','source'=>'category','detail'=>'Missing required field');
            $this->dieWithErrors($errors);
        }

        $rel = $this->categoryRelativeDir($data['category']);
        if ($rel === false) {
            $errors[]=array('status'=>'422','source'=>'category','detail'=>'Invalid category');
            $this->dieWithErrors($errors);
        }

        $maxUpload = intval($f3->get('MAX_UPLOAD_SIZE'));
        if(!isset($FILES['file']) || !is_array($FILES['file'])) {
            $errors[]=array('status'=>'422','detail'=>'Missing upload file');
            $this->dieWithErrors($errors);
        }

        if(!isset($FILES['file']['error']) || $FILES['file']['error'] !== UPLOAD_ERR_OK) {
            $errors[]=array('status'=>'422','detail'=>'Upload failed');
            $this->dieWithErrors($errors);
        }

        if (isset($FILES['file']['size']) && intval($FILES['file']['size']) > $maxUpload) {
            $errors[]=array('status'=>'413','detail'=>'Uploaded file exceeds size limit');
            $this->dieWithErrors($errors);
        }

        $tmp = $FILES['file']['tmp_name'];
        if (!is_uploaded_file($tmp) || !security::isWavUpload($tmp)) {
            $errors[]=array('status'=>'422','detail'=>'Only wav files with safe names are supported');
            $this->dieWithErrors($errors);
        }
        $actualfilename = $FILES['file']['name'];
        $ext = strtolower(pathinfo($actualfilename, PATHINFO_EXTENSION));
        $fname = isset($input['filename']) ? $input['filename'] : $FILES['file']['name'];
        $fname = security::safeFilename($fname);
        if ($fname === '' || $ext !== 'wav' || !preg_match('/\.wav$/i', $fname)) {
            $errors[]=array('status'=>'422','detail'=>'Only wav files with safe names are supported');
            $this->dieWithErrors($errors);
        }

        $relative = ($rel === '') ? $fname : $rel . '/' . $fname;
        $baseReal = realpath(self::MOH_BASE);
        if ($baseReal === false) {
            $errors[]=array('status'=>'503','detail'=>'Music-on-hold base directory unavailable');
            $this->dieWithErrors($errors);
        }
        if ($rel !== '') {
            $catDir = $baseReal . '/' . $rel;
            if (!is_dir($catDir)) {
                $errors[]=array('status'=>'404','detail'=>'Category directory not found');
                $this->dieWithErrors($errors);
            }
            $catReal = realpath($catDir);
            if ($catReal === false || strpos($catReal, $baseReal) !== 0) {
                $errors[]=array('status'=>'422','detail'=>'Invalid category path');
                $this->dieWithErrors($errors);
            }
            $output = $catReal . '/' . $fname;
        } else {
            $output = $baseReal . '/' . $fname;
        }

        $resolved = security::resolveUnderBase(self::MOH_BASE, $relative);
        if ($resolved === false) {
            $errors[]=array('status'=>'422','detail'=>'Invalid destination path');
            $this->dieWithErrors($errors);
        }
        $output = $resolved;

        if(move_uploaded_file($tmp, $output)) {
            $convertido = preg_replace('/\.wav$/i', '-downsample.wav', $output);
            if (!security::runSoxConvert($output, $convertido)) {
                @unlink($output);
                @unlink($convertido);
                $errors[]=array('status'=>'500','detail'=>'Audio conversion failed');
                $this->dieWithErrors($errors);
            }
            unlink($output);
            copy($convertido, $output);
            unlink($convertido);
            @chmod($output, 0640);
            security::logEvent('config_mutation', array(
                'action' => 'moh_upload',
                'category' => $rel === '' ? 'default' : $rel
            ));
            return ($rel === '') ? 'default' : $rel;
        }
        return '';
    }

    function delete($f3,$from_child) {

        $errors=array();

        if($f3->get('PARAMS.id')=='') {
            $errors[]=array('status'=>'405','detail'=>'Cannot delete if no ID is supplied');
            $this->dieWithErrors($errors);
        }
        $id = $f3->get('PARAMS.id');

        if(preg_match("/^file\^/",$id)) {
           list ($nada,$category,$id_to_delete) = preg_split("/\^/",$id);
           $rel = $this->categoryRelativeDir($category);
           if ($rel === false) {
               $errors[]=array('status'=>'422','detail'=>'Invalid category');
               $this->dieWithErrors($errors);
           }
        
           $rows = $this->get_music();
           foreach($rows as $idx=>$data) {
                if($data['category']==($rel === '' ? 'default' : $rel) || $data['category']==$category) {
                    if (!isset($data['files'][$id_to_delete])) {
                        continue;
                    }
                    $safeName = security::safeFilename($data['files'][$id_to_delete]);
                    if ($safeName === '') {
                        continue;
                    }
                    $relative = ($rel === '') ? $safeName : $rel . '/' . $safeName;
                    $file_to_delete = security::resolveUnderBase(self::MOH_BASE, $relative);
                    if($file_to_delete !== false && is_file($file_to_delete)) {
                        $ret = unlink($file_to_delete);
                        if(!$ret) {
                            $errors[]=array('status'=>'405','detail'=>'Could not remove file');
                            $this->dieWithErrors($errors);
                        }
                        security::logEvent('config_mutation', array('action' => 'moh_delete_file'));
                    }
                }
            }
        } else {
            $allids = explode(",",$f3->get('PARAMS.id'));
            foreach($allids as $category) {
                $rel = $this->categoryRelativeDir($category);
                if ($rel === false || $rel === '') {
                    $errors[]=array('status'=>'422','detail'=>'Removal of default MOH category is forbidden');
                    $this->dieWithErrors($errors);
                }
                $dir_to_delete = security::resolveUnderBase(self::MOH_BASE, $rel);
                if ($dir_to_delete === false || !is_dir($dir_to_delete)) {
                    $errors[]=array('status'=>'404','detail'=>'Category not found');
                    $this->dieWithErrors($errors);
                }
                $randomfile = $dir_to_delete.'/.random';
                if(is_file($randomfile)) {
                    unlink($randomfile);
                }
                $ret = rmdir($dir_to_delete);
                if(!$ret) {
                    $errors[]=array('status'=>'405','detail'=>'Could not remove directory');
                    $this->dieWithErrors($errors);
                }
            }

            security::logEvent('config_mutation', array('action' => 'moh_delete_category'));
            $this->applyChanges(array());

        }

    }

}
