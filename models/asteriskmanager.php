<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  +----------------------------------------------------------------------+
  | Issabel version 4.0                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2018 Issabel Foundation                                |
  +----------------------------------------------------------------------+
  | This program is free software: you can redistribute it and/or modify |
  | it under the terms of the GNU General Public License as published by |
  | the Free Software Foundation, either version 3 of the License, or    |
  | (at your option) any later version.                                  |
  |                                                                      |
  | This program is distributed in the hope that it will be useful,      |
  | but WITHOUT ANY WARRANTY; without even the implied warranty of       |
  | MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the        |
  | GNU General Public License for more details.                         |
  |                                                                      |
  | You should have received a copy of the GNU General Public License    |
  | along with this program.  If not, see <http://www.gnu.org/licenses/> |
  +----------------------------------------------------------------------+
  | The Initial Developer of the Original Code is Issabel LLC            |
  +----------------------------------------------------------------------+
  $Id: asteriskmanager.php, Wed 22 Apr 2020 02:01:21 PM EDT, nicolas@issabel.com
*/

class asteriskmanager
{
    var $config;
    var $socket = NULL;
    var $server;
    var $port;
    var $event_handlers;
    var $waits_for_response = 1;
    var $debug = 0;

    function __construct($config=NULL, $optconfig=array())
    {
        // Defaults contain no credentials — callers must supply username/secret.
        if(!isset($this->config['asmanager']['server'])) $this->config['asmanager']['server'] = 'localhost';
        if(!isset($this->config['asmanager']['port'])) $this->config['asmanager']['port'] = 5038;
        if(!isset($this->config['asmanager']['username'])) $this->config['asmanager']['username'] = '';
        if(!isset($this->config['asmanager']['secret'])) $this->config['asmanager']['secret'] = '';
    }

    private function unsafeRequest() {
        if (class_exists('security', false)) {
            security::logEvent('authorization_failure', array('reason' => 'unsafe_ami_input'));
        }
        return array('Response' => 'Error', 'Message' => 'Invalid or unsafe AMI request');
    }

    private function amiHeaderSafe($name, $value) {
        if (!is_string($name) || !preg_match('/^[A-Za-z][A-Za-z0-9_-]*$/', $name)) {
            return false;
        }
        if (strcasecmp($name, 'Action') === 0) {
            return false;
        }
        if ($value !== null && !is_scalar($value)) {
            return false;
        }
        return !preg_match('/[\x00-\x1f\x7f]/', (string)$value);
    }

    // Literal telephony channels only. Local channels may use the usual /n and /j flags.
    private function safeCallChannel($channel) {
        return is_string($channel)
            && preg_match('~^(?:(?:PJSIP|SIP|IAX2|DAHDI)/[A-Za-z0-9_+*#.@:-]+(?:/[A-Za-z0-9_+*#.@:-]+)?|Local/[A-Za-z0-9_+*#.-]+@[A-Za-z0-9_.-]+(?:/[njmb]+)?)$~i', $channel);
    }

    private function safeOriginateData($application, $data) {
        switch (strtolower($application)) {
        case 'dial':
            $parts = explode(',', $data);
            if (count($parts) > 2 || (isset($parts[1]) && !preg_match('/^[0-9]{1,5}$/', $parts[1]))) {
                return false;
            }
            foreach (explode('&', $parts[0]) as $target) {
                if (!$this->safeCallChannel($target)) {
                    return false;
                }
            }
            return true;
        case 'playback':
            return preg_match('~^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*(?:&[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)*$~', $data)
                && strpos($data, '..') === false;
        case 'wait':
        case 'busy':
        case 'congestion':
            return $data === '' || preg_match('/^[0-9]{1,5}(?:\.[0-9]{1,3})?$/', $data);
        case 'answer':
        case 'hangup':
        case 'ringing':
        case 'echo':
            return $data === '' || (strtolower($application) === 'hangup' && preg_match('/^[0-9]{1,3}$/', $data));
        default:
            return false;
        }
    }

    private function safeDbToken($value) {
        return is_scalar($value) && preg_match('~^[A-Za-z0-9_./+*#:@ -]*$~', (string)$value);
    }

    function send_request($action, $parameters=array(), $wait_response=1) {
        if (!is_string($action) || !preg_match('/^[A-Za-z][A-Za-z0-9_-]*$/', $action) || !is_array($parameters)) {
            return $this->unsafeRequest();
        }
        $req = "Action: $action\r\n";
        foreach($parameters as $var=>$val) {
            if (!$this->amiHeaderSafe($var, $val)) {
                return $this->unsafeRequest();
            }
            $req .= "$var: $val\r\n";
        }
        $req .= "\r\n";
        fwrite($this->socket, $req);

        if($wait_response==1) {

            $response = $this->wait_response();
            if($action == 'Command' && empty($response['data']) && !empty($response['Output'])) {
                $response['data'] = $response['Output'];
                unset($response['Output']);
            }
            return $response;

        } else {
            return true;
        }
    }


    function wait_response($allow_timeout = false, $return_on_event = false) {
        $timeout = false;
        do {
            $type = NULL;
            $parameters = array();

            if(!is_resource($this->socket)) {
                $this->log("AMI Socket closed, returning false");
                return false;
            }

            if (feof($this->socket) || !$this->socket) {
                $this->log("Got EOF in wait_response() from socket waiting for response, returning false",10);
                return false;
            }
            $buffer = trim(fgets($this->socket, 4096));
            while($buffer != '') {
                $a = strpos($buffer, ':');
                if($a) {
                    if(!count($parameters)) {// first line in a response?
                        $type = strtolower(substr($buffer, 0, $a));
                        if(substr($buffer, $a + 2) == 'Follows') {
                            // A 'follows' response means there is a multiline field that follows.
                            $parameters['data'] = '';
                            $buff = fgets($this->socket, 4096);
                            while(substr($buff, 0, 6) != '--END ') {
                                $parameters['data'] .= $buff;
                                $buff = fgets($this->socket, 4096);
                            }
                        }
                    } elseif(count($parameters) == 2) {
                        if($parameters['Response'] == "Success" && isset($parameters['Message']) && $parameters['Message'] == 'Command output follows') {
                            // A 'Command output follows' response means there is a muiltiline field that follows.
                            $parameters['data'] = "Privilege: Command\n"; //Add this to make Asterisk 16 look/work like < 13
                            $parameters['data'] .= preg_replace("/^Output:\s*/","",$buffer)."\n";
                            $buff = fgets($this->socket, 4096);
                            while($buff !== "\r\n") {
                                $buff = preg_replace("/^Output:\s*/","",$buff);
                                $parameters['data'] .= trim($buff)."\n";
                                $buff = fgets($this->socket, 4096);
                            }
                            break;
                        }
                    }

                    // store parameter in $parameters
                    $parameters[substr($buffer, 0, $a)] = substr($buffer, $a + 2);
                }
                $buffer = trim(fgets($this->socket, 4096));
            }

            // process response
            switch($type) {
                case '': // timeout occured
                $timeout = $allow_timeout;
                    break;
                case 'event':
                    $this->process_event($parameters);
                    break;
                case 'response':
                case 'message':
                    break;
                default:
                    $this->log('Unhandled response packet ('.$type.') from Manager: ' . print_r($parameters, true));
                    break;
            }
        } while(($return_on_event && ($type != 'event' && $type != 'response' && $type != 'message' && !$timeout)) || (!$return_on_event && ($type != 'response' && $type != 'message' && !$timeout)));
        return $parameters;
    }

    function connect($server=NULL, $username=NULL, $secret=NULL, $events='off', &$errors)
    {
        // use config if not specified
        if(is_null($server))   $server = $this->config['asmanager']['server'];
        if(is_null($username)) $username = $this->config['asmanager']['username'];
        if(is_null($secret))   $secret = $this->config['asmanager']['secret'];

        // get port from server if specified
        if(strpos($server, ':') !== false) {
            $c = explode(':', $server);
            $this->server = $c[0];
            $this->port = $c[1];
        } else {
            $this->server = $server;
            $this->port = $this->config['asmanager']['port'];
        }

        $errno = $errstr = NULL;
        $this->socket = @fsockopen($this->server, $this->port, $errno, $errstr);
        if(!$this->socket)
        {
            $this->log("Unable to connect to manager {$this->server}:{$this->port} ($errno): $errstr");
            $errors[]=array('status'=>'500','source'=>'Asterisk Manager','detail'=>"Unable to connect to manager {$this->server}:{$this->port} ($errno): $errstr");
            return false;
        }

        // read the header
        $str = fgets($this->socket);
        if($str == false) {
            // a problem.
            $this->log("Asterisk Manager header not received.");
            $errors[]=array('status'=>'500','source'=>'Asterisk Manager','detail'=>'Connection header not received');
            return false;
        }

        // If its an old asterisk, we do not receive resopnse from UserEvents so we have to signal this somehow
        if(preg_match("/Asterisk Call Manager\/1.0/",$str)) {
            $this->waits_for_response = 0;
        }

        // login
        $res = $this->send_request('login', array('Username'=>$username, 'Secret'=>$secret, 'Events'=>$events));
        if($res['Response']=='Error') {
            $errors[]=array('status'=>'500','source'=>'Asterisk Manager','detail'=>$res['Message']);
            return false;
        }

        return true;
    }

    function disconnect() {
        $this->logoff();
        fclose($this->socket);
    }

    function Command($command) {
        if (!is_string($command) || $command === '' || strlen($command) > 512
            || preg_match('/[\x00-\x1f\x7f]/', $command)) {
            return $this->unsafeRequest();
        }
        return $this->send_request('Command', array('Command'=>$command));
    }

    function Events($eventmask) {
        return $this->send_request('Events', array('EventMask'=>$eventmask));
    }

    function ExtensionState($exten, $context, $actionid) {
        return $this->send_request('ExtensionState', array('Exten'=>$exten, 'Context'=>$context, 'ActionID'=>$actionid));
    }

    function GetVar($channel, $variable) {
        // AMI GetVar may evaluate dialplan functions; only literal variables.
        if (!is_string($variable) || !preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/', $variable)) {
            return $this->unsafeRequest();
        }
        return $this->send_request('GetVar', array('Channel'=>$channel, 'Variable'=>$variable));
    }

    function Ping() {
        return $this->send_request('Ping');
    }

    function WaitEvent($timeout) {
        return $this->send_request('WaitEvent',array('Timeout'=>$timeout));
    }

    function Hangup($channel,$cause='') {
        if ($channel !== '' && $channel !== null && (!is_string($channel)
            || !preg_match('/^[A-Za-z0-9_\/@.:*+-]+$/', $channel))) {
            return $this->unsafeRequest();
        }
        if ($cause !== '' && $cause !== null && !preg_match('/^[0-9]{1,3}$/', (string)$cause)) {
            return $this->unsafeRequest();
        }
        return $this->send_request('Hangup', array('Channel'=>$channel,'Cause'=>$cause));
    }

    function IAXPeers() {
        return $this->send_request('IAXPeers');
    }

    function Logoff() {
        return $this->send_request('Logoff');
    }

    function Monitor($channel, $file) {
        if (($channel !== '' && $channel !== null && (!is_string($channel)
                || !preg_match('/^[A-Za-z0-9_\/@.:*+-]+$/', $channel)))
            || ($file !== '' && $file !== null && (!is_string($file)
                || strpos($file, '..') !== false
                || !preg_match('/^[A-Za-z0-9_.\/-]+$/', $file)))) {
            return $this->unsafeRequest();
        }
        return $this->send_request('Monitor', array('Channel'=>$channel, 'File'=>$file));
    }

    function UserEvent($event, $headers) {
        if (!is_array($headers) || (!is_string($event) && !is_numeric($event))) {
            return $this->unsafeRequest();
        }
        if (!preg_match('/^[A-Za-z][A-Za-z0-9_-]*$/', (string)$event)) {
            return $this->unsafeRequest();
        }
        $clean = array();
        foreach ($headers as $key => $value) {
            $name = (string)$key;
            if (in_array(strtolower($name), array('action', 'userevent', 'actionid', 'event'), true)) {
                continue;
            }
            if (!preg_match('/^[A-Za-z][A-Za-z0-9_-]*$/', $name) || (!is_scalar($value) && $value !== null)) {
                continue;
            }
            $clean[$name] = $value;
        }
        $eventheader['UserEvent']=$event;
        $finalheaders = array_merge($eventheader, $clean);
        return $this->send_request('UserEvent', $finalheaders, $this->waits_for_response);
    }

    function Queues() {
        return $this->send_request('Queues');
    }

    function QueueStatus($queue='') {
        if($queue<>'') {
            return $this->send_request('QueueStatus',array('Queue'=>$queue),1);
        } else {
            return $this->send_request('QueueStatus',array(),1);
        }
    }

    function Reload() {
        return $this->send_request('Reload');
    }

    function Originate($channel, $exten, $context, $priority, $timeout, $callerid, $variable, $account, $application, $data)
    {
        foreach (array($channel, $exten, $context, $priority, $timeout, $callerid, $variable, $account, $application, $data) as $value) {
            if (($value !== null && !is_scalar($value)) || strlen((string)$value) > 4096
                || preg_match('/[\x00-\x1f\x7f]/', (string)$value)
                || strpos((string)$value, '$') !== false) {
                return $this->unsafeRequest();
            }
        }
        if (!$this->safeCallChannel($channel)
            || ($exten !== null && $exten !== '' && !preg_match('/^[A-Za-z0-9_+*#.-]+$/', (string)$exten))
            || ($context !== null && $context !== '' && !preg_match('/^[A-Za-z0-9_.-]+$/', (string)$context))
            || ($priority !== null && $priority !== '' && !preg_match('/^[1-9][0-9]{0,5}$/', (string)$priority))
            || ($timeout !== null && $timeout !== '' && !preg_match('/^[0-9]{1,9}$/', (string)$timeout))) {
            return $this->unsafeRequest();
        }

        if ((string)$application !== '') {
            if (!$this->safeOriginateData((string)$application, (string)$data)) {
                return $this->unsafeRequest();
            }
        } elseif ((string)$exten === '' || (string)$context === '' || (string)$data !== '') {
            return $this->unsafeRequest();
        }

        if ((string)$variable !== '') {
            foreach (preg_split('/[,|]/', (string)$variable) as $assignment) {
                if (!preg_match('/^[A-Za-z_][A-Za-z0-9_]*=/', $assignment) || strpbrk($assignment, '(){}[];\\') !== false) {
                    return $this->unsafeRequest();
                }
            }
        }

        $parameters = array();
        if($channel) $parameters['Channel'] = $channel;
        if($exten) $parameters['Exten'] = $exten;
        if($context) $parameters['Context'] = $context;
        if($priority) $parameters['Priority'] = $priority;
        if($timeout) $parameters['Timeout'] = $timeout;
        if($callerid) $parameters['CallerID'] = $callerid;
        if($variable) $parameters['Variable'] = $variable;
        if($account) $parameters['Account'] = $account;
        if($application) $parameters['Application'] = $application;
        if($data) $parameters['Data'] = $data;
        return $this->send_request('Originate', $parameters);
    }

    function Status($channel='') {
        if($channel<>'') {
            return $this->send_request('Status', array('Channel'=>$channel));
        } else {
            return $this->send_request('Status');
        }
    }

    function QueueAdd($queue, $interface, $penalty, $paused, $membername, $stateinterface)
    {
        $parameters = array();
        if($queue) $parameters['Queue']                   = $queue;
        if($interface) $parameters['Interface']           = $interface;
        if($penalty) $parameters['Penalty']               = $penalty;
        if($paused) $parameters['Paused']                 = $paused;
        if($membername) $parameters['MemberName']         = $membername;
        if($stateinterface) $parameters['StateInterface'] = $stateinterface;
        $ret = $this->send_request('QueueAdd', $parameters);
        return $ret;
    }

    function QueueLog($options) {
        return $this->send_request('QueueLog', $options );
    }

    function QueueUnpause($queue, $interface)
    {
        $parameters = array();
        if($queue) $parameters['Queue']         = $queue;
        if($interface) $parameters['Interface'] = $interface;
        $parameters['Paused']       = 0;
        $ret = $this->send_request('QueuePause', $parameters);
        return $ret;
    }

    function QueuePause($queue, $interface)
    {
        $parameters = array();
        if($queue) $parameters['Queue']         = $queue;
        if($interface) $parameters['Interface'] = $interface;
        $parameters['Paused']       = 1;
        $ret = $this->send_request('QueuePause', $parameters);
        return $ret;
    }

    function QueueRemove($queue, $interface)
    {
        $parameters = array();
        if($queue) $parameters['Queue']         = $queue;
        if($interface) $parameters['Interface'] = $interface;
        $ret = $this->send_request('QueueRemove', $parameters);
        return $ret;
    }

    function DatabaseShow($family='') {
        if ($family === null) {
            $family = '';
        }
        if (!$this->safeDbToken($family)) {
            return array();
        }
        $r = $this->command("database show $family");

        $data = explode("\n",$r["data"]);
        $db   = array();

        // Remove the Privilege => Command initial entry that comes from the heading
        //
        array_shift($data);
        foreach ($data as $line) {
            $temp = explode(":",$line,2);
            if (trim($temp[0]) != '' && count($temp) == 2) {
                $temp[1] = isset($temp[1])?$temp[1]:null;
                $db[ trim($temp[0]) ] = trim($temp[1]);
            }
        }
        return $db;
    }

    function DatabaseGet($family, $key) {
        if (!$this->safeDbToken($family) || !$this->safeDbToken($key)) {
            return false;
        }
        $r = $this->command("database get ".str_replace(" ","/",$family)." ".str_replace(" ","/",$key));
        $data = strpos($r["data"],"Value:");
        if ($data !== false) {
            return trim(substr($r["data"],6+$data));
        } else {
            return false;
        }
    }

    function DatabasePut($family, $key, $value) {
        if (!$this->safeDbToken($family) || !$this->safeDbToken($key) || !is_scalar($value)
            || preg_match('/[\x00-\x1f\x7f"\\\\]/', (string)$value)) {
            return false;
        }
        $command = "database put ".str_replace(" ","/",$family)." ".str_replace(" ","/",$key)." \"".$value."\"";
        $r = $this->command($command);
        if(preg_match("/Updated database successfully/",$r['data'])) { return true; } else { return false;  }
    }

    function DatabaseDel($family, $key) {
        if (!$this->safeDbToken($family) || !$this->safeDbToken($key)) {
            return false;
        }
        $command = "database del ".str_replace(" ","/",$family)." ".str_replace(" ","/",$key);
        $r = $this->command($command);
        return isset($r['data']) && preg_match("/Database entry removed/", $r['data']) === 1;
    }

    function DatabaseDelTree($family) {
        if (!$this->safeDbToken($family)) {
            return false;
        }
        $command = "database deltree ".str_replace(" ","/",$family);
        $r = $this->command($command);
        return isset($r['data']) && preg_match("/database entries removed/", $r['data']) === 1;
    }

    function log($message, $level=1) {
        if($this->debug==1) {
            error_log(date('r') . ' - ' . $message);
        }
    }

    /**
     * Add event handler
     *
     * Known Events include ( http://www.voip-info.org/wiki-asterisk+manager+events )
     *   Link - Fired when two voice channels are linked together and voice data exchange commences.
     *   Unlink - Fired when a link between two voice channels is discontinued, for example, just before call completion.
     *   Newexten -
     *   Hangup -
     *   Newchannel -
     *   Newstate -
     *   Reload - Fired when the "RELOAD" console command is executed.
     *   Shutdown -
     *   ExtensionStatus -
     *   Rename -
     *   Newcallerid -
     *   Alarm -
     *   AlarmClear -
     *   Agentcallbacklogoff -
     *   Agentcallbacklogin -
     *   Agentlogoff -
     *   MeetmeJoin -
     *   MessageWaiting -
     *   join -
     *   leave -
     *   AgentCalled -
     *   ParkedCall -
     *   Cdr -
     *   ParkedCallsComplete -
     *   QueueParams -
     *   QueueMember -
     *   QueueStatusEnd -
     *   Status -
     *   StatusComplete -
     *   ZapShowChannels -
     *   ZapShowChannelsComplete -
     *
     * @param string $event type or * for default handler
     * @param string $callback function
     * @return boolean sucess
     */
    function add_event_handler($event, $callback) {
        $event = strtolower($event);
        if(isset($this->event_handlers[$event]))
        {
            $this->log("$event handler is already defined, not over-writing.");
            return false;
        }
        $this->event_handlers[$event] = $callback;
        return true;
    }

    /**
     * Process event
     *
     * @access private
     * @param array $parameters
     * @return mixed result of event handler or false if no handler was found
     */
    function process_event($parameters)
    {
        $ret = false;
        $e = strtolower($parameters['Event']);

        $handler = '';
        if(isset($this->event_handlers[$e])) $handler = $this->event_handlers[$e];
        elseif(isset($this->event_handlers['*'])) $handler = $this->event_handlers['*'];

        if(is_array($handler)) {
            if(method_exists($handler[0],$handler[1])) {
               $ret = call_user_func($handler, $e, $parameters, $this->server, $this->port);
            }
        } else {
            if(function_exists($handler)) {
                $this->log("Execute handler $handler");
                $ret = $handler($e, $parameters, $this->server, $this->port);
            }
        }

        return $ret;
    }

}
?>
