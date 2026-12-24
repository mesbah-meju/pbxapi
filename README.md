# Automas API

Secure PBX integration gateway by **Automas Technologies**.

# Table of contents

1. [Installation](#installation)
2. [Usage](#usage)
	1. [Authentication](#authentication)
	2. [Extensions](#extensions)
		1. [Retrieve All](#extensions_retrieve_all)
		2. [Retrieve One](#extensions_retrieve_one)
		3. [Insert with automatic extension assignment](#extensions_insert)
		4. [Insert specifying extension number](#extensions_insertspecify)
		5. [Update](#extensions_update)
		6. [Delete](#extensions_delete)
	3. [Ring Groups](#ringgroups)
		1. [Retrieve All](#ringgroups_retrieve_all)
		2. [Retrieve One](#ringgroups_retrieve_one)
		3. [Insert with automatic extension assignment](#ringgroups_insert)
		4. [Insert specifying extension number](#ringgroups_insertspecify)
		5. [Update](#ringgroups_update)
		6. [Delete](#ringgroups_delete)

***

<a name='installation'></a>
## Installation

Deploy Automas API from a verified GitHub release package on Issabel 5 / Rocky Linux 8:

```bash
bash verify-release.sh automasapi-v1.0.2.tar.gz
tar -xzf automasapi-v1.0.2.tar.gz
cd automasapi-v1.0.2
sudo bash install.sh          # fresh install
sudo bash update.sh           # existing installation
sudo automasapi-ctl health
sudo automasapi-ctl trusted-ip status
sudo automasapi-ctl security status
sudo automasapi-ctl security report
# optional named administrator with an SSH key; sudo is never granted automatically:
# sudo automasapi-ctl admin prepare --user opsadmin --pubkey /root/opsadmin.pub
# sudo automasapi-ctl admin verify --user opsadmin
# optional after a verified named-admin session:
# sudo bash install.sh --apply-ssh-hardening
# optional after independent AMI/MariaDB/SSH IPs are confirmed:
# printf '%s\n' 203.0.113.10 >/var/lib/automasapi/install-state/approved-ssh-ips
# printf '%s\n' 203.0.113.10 >/var/lib/automasapi/install-state/approved-ami-ips
# printf '%s\n' 203.0.113.10 >/var/lib/automasapi/install-state/approved-mariadb-ips
# sudo bash install.sh --apply-network-restrictions
# optional after MariaDB/AMI inventories are reviewed:
# sudo bash install.sh --apply-mariadb-hardening
# sudo bash install.sh --apply-ami-hardening
sudo automasapi-ctl security monitor
sudo automasapi-ctl security scan
sudo automasapi-ctl security advisories          # vendor advisories, e.g. RLSA-2026:121604
sudo automasapi-ctl security hardening status    # headers, ModSecurity (DetectionOnly), auditd, auth audit
# optional after review; PHP/Asterisk/PBX packages are never patched automatically:
# sudo automasapi-ctl security patch --advisory ID --confirm
# sudo automasapi-ctl security allow ami add 203.0.113.20
# optional Issabel theme:
# sudo bash install.sh --with-automas-theme
# sudo automasapi-ctl theme status
```

- Application code: `/opt/automasapi`
- Public entry and landing page: `/var/www/html/pbxapi` by default
- Configuration: `/etc/automasapi/automasapi.conf`

See `docs/DISTRIBUTION.md` for GitHub release setup, private asset download (including PuTTY), and verification.  
See `docs/INSTALL.md` for install, update, uninstall, rollback, and optional firewall approval.  
See `docs/COMPATIBILITY.md` for ERP / e-commerce client compatibility notes.  
See `docs/CDR_REPAIR.md` for CDR retrieval (`/cdr/records`, `/cdr/latest`, `/cdr/bounds`, `/cdr/schema`), direct PBX CDR reports (`/callsummary`, `/calllogs`, `/callrecording`, `/calllivestatus`) and authenticated schema repair.  
See `docs/RELEASE.md` for maintainer release packaging.  
See `CHANGELOG.md` for release notes.

***

<a name='usage'></a>
## Usage

Send GET, POST, PUT, and DELETE requests to `https://yourserver/pbxapi/resource`.  
To act on one item, use `https://yourserver/pbxapi/resource/id`.

Verbs that accept the item id are GET, DELETE, and PUT

So you can get, delete or update one particular item.

POST does not allow an ID as it will create a new resource on the next available ID and return a Location header with the newly created id.

<a name='authentication'></a>
### Authentication

Before doing anything, you must get an access token. Authenticate with the existing **Issabel AMI admin** credentials (`admin` + `amiadminpwd` from `/etc/issabel.conf`). Optionally configure dedicated Automas API credentials. No separate Automas AMI account is required.

*Example (Issabel AMI)*

>curl -k -X POST -H 'Content-Type: application/json' --data '{"user":"admin","password":"YOUR_AMI_PASSWORD"}' https://localhost/automasapi/authenticate

*Response*

```json
{ 
  "access_token": "<redacted>",
  "expires_in": 3600,
  "refresh_token": "<redacted>",
  "token_type": "Bearer"
}
```

Use the access_token in the `Authorization: Bearer` header on following requests:

```
export TOKEN='<access_token_from_authenticate_response>'
```

Access token expires after some time, once that happens, you will receive an 'expired' status response. Renew via **POST** (never put tokens in the URL):

>curl -k -X POST -H 'Content-Type: application/json' --data '{"refresh_token":"<refresh_token>"}' https://localhost/automasapi/authenticate/renewtoken

Legacy renew (tokens may appear in access logs — prefer POST):

>curl -k 'https://localhost/automasapi/authenticate/renewtoken?refresh_token=<refresh_token>&access_token=<access_token>'

**Secrets in responses:** Authenticated clients receive SIP/trunk secrets by default for ERP/WebRTC compatibility. Optional stricter mode: `automasapi_redact_secrets=1`.

***

<a name='extensions'></a>
### Extensions

This resource lets you access extensions on your Issabel PBX system

<a name='extensions_retrieve_all'></a>
#### RETRIEVE ALL EXTENSIONS

Send a GET request to _/automasapi/extensions_

*Example*

>curl -s -k -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions | python -m json.tool

*Response:*

```json
{
    "results": [
    {
            "dial": "SIP/1000",
            "extension": "1000",
            "name": "Antonio",
            "secret": "[redacted]",
            "tech": "sip"

    },
    {
            "dial": "SIP/1001",
            "extension": "1001",
            "name": "Jose",
            "secret": "[redacted]",
            "tech": "sip"

    },
    {
            "dial": "SIP/1002",
            "extension": "1002",
            "name": "Maria Granuja",
            "secret": "[redacted]",
            "tech": "sip"

    },
    {
            "dial": "SIP/1003",
            "extension": "1003",
            "name": "Pedro Picapiedras",
            "secret": "[redacted]",
            "tech": "sip"

    }
        ]

}
```

<a name='extensions_retrieve_one'></a>
#### RETRIEVE ONE

Send a GET request to _/automasapi/extensions/id_ where id is the extension number

*Example*

>curl -k -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions/1002 | python -m json.tool

*Response*

```json
{
    "results": [
    {
            "dial": "SIP/1002",
            "extension": "1002",
            "name": "Maria Granuja",
            "secret": "[redacted]",
            "tech": "sip"

    }

        ]

}
```
<a name='extensions_insert'></a>
#### CREATE A NEW EXTENSION (without specifying extension number)

Send a POST request to _/automasapi/extensions_

Any time you create a new extension, the PBX will apply the changes/configuration automatically. If you want to disable this (because you are doing a batch of calls for example), then you must pass the reload variable with value 0 or false

Some variables you can use:

* name: Name of user/extension
* ringtimer: seconds to ring extension
* voicemail: [ novm | default ]
* recording_in_internal: [ always | dontcare | never ]
* recording_in_external: [ always | dontcare | never  ]
* recording_out_internal: [ always | dontcare | never  ]
* recording_out_external: [ always | dontcare | never  ]

Variables should be sent in JSON format, with the header application/json

*Example*

>curl -v -k -X POST -d '{"name":"Some Name","voicemail":"novm","ringtimer":"30"}' -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions

*Return*

HTTP Status:   HTTP/1.1 201 Created  
HTTP Location header: https://localhost/automasapi/extensions/{extension}  
(where {extension} is the next available extension number automatically selected by the system )  

*Response*

There is no response body

##### Apply changes

Any time you create, update or delete a new extension, the PBX will apply the changes/configuration automatically. If you want to disable this (because you are doing a batch of calls for example), then you must pass the reload variable with value 1 or true


<a name='extensions_insertspecify'></a>
#### CREATE A NEW EXTENSION (specifying extension number)

Send a PUT request to _/automasapi/extensions/{extension}_ with the same variables as POST. If {extension} already exists, it will perform an update of data. Remember that variables should be sent in JSON format in the request body.


*Example*

>curl -v -k -X PUT -d '{"name":"Daniel","secret":"YOUR_NEW_SECRET"}'  -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions/1005

*Return*

HTTP Status: HTTP/1.1 200 OK  
HTTP Location header: https://localhost/automasapi/extensions/{extension}  
Location is only set if the resource was created instead of updated  

*Response*

There is no response body

<a name='extensions_update'></a>
#### UPDATE AN EXTENSION

Send a PUT request to _/automasapi/extensions/{extension}_ passing the variables you want to update where {extension} already exists on the system, otherwise it will be insert a new one.

*Example*

>curl -v -k -X PUT -d '{"secret":"YOUR_NEW_SECRET"}'  -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions/1005

*Return*

HTTP Status: HTTP/1.1 200 OK

*Response*

There is no response body


<a name='extensions_delete'></a>
#### DELETE AN EXTENSION

Send a DELETE request to */automasapi/extensions/{extension},[{more},{extensions}]*

Notice that you can specify one extension or multiple extensions separated by comma.

*Example*

Delete extension 1005:

>curl -v -L -k -X DELETE -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions/1005


Delete extensions 1005 and 1006:

>curl -v -L -k -X DELETE -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions/1005,1006

*Return*

HTTP Status: HTTP/1.1 200 OK

*Response*

There is no response body

***

<a name='ringgroups'></a>
### Ring Groups

This resource lets you access ring groups on your Issabel PBX system:


<a name='ringgroups_retrieve_all'></a>
#### RETRIEVE ALL RING GROUPS

Send a GET request to /automasapi/ringgroups

*Example*

>curl -s -k -H "Authorization: Bearer $TOKEN://localhost/automasapi/ringgroups | python -m json.tool

*Response:*
```json
{
    "results": [
        {
            "change_callerid": "default",
            "destination": "from-internal,600,1",
            "extension": "600",
            "extension_list": [
                "200",
                "201"
            ],
            "fixed_callerid": "",
            "id": "600",
            "name": "Sales",
            "strategy": "ringall"
        }
    ]
}
```

<a name='ringgroups_retrieve_one'></a>
#### RETRIEVE ONE PARTICULAR RING GROUP DISPLAYING ALL AVAILABLE FIELDS

Some entities have lots of configuration fields available. For making things simpler, default views will list the most important/key fields from a particular entity. If you want to display all available fields, you can append fields=* at the end of the URI to get all fields, or you can also list a a specific list of fields delimited by commas. Here is an example to get ring groups with all available fields:

>curl -s -k -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/ringgroups/600?fields=* | python -m json.tool

*Response:*
```json
{
    "results": [
        {
            "alert_info": "",
            "announce_id": 0,
            "change_callerid": "default",
            "cid_name_prefix": "",
            "confirm_calls": "off",
            "destination": "from-internal,600,1",
            "destination_if_no_answer": "app-blackhole,hangup,1",
            "enable_call_pickup": "off",
            "extension": "600",
            "extension_list": [
                "200",
                "201"
            ],
            "fixed_callerid": "",
            "id": "600",
            "ignore_call_forward_settings": "off",
            "music_on_hold_ringing": "Ring",
            "name": "Sales",
            "recording": "dontcare",
            "remote_announce_id": 0,
            "ring_time": 20,
            "skip_busy_agent": "off",
            "strategy": "ringall",
            "too_late_announce_id": 0
        }
    ]
}
```

<a name='ringgroups_insert'></a>
#### CREATE A NEW RING GROUP (without specifying extension number)

Send a POST request to _/automasapi/ringgroups_

*Required Fields*: It is mandatory to send an 'extension_list' in the JSON payload when creating a new ring group.

Any time you create a new ring group, the PBX will apply the changes/configuration automatically. If you want to disable this (because you are doing a batch of calls for example), then you must pass the reload variable with value 0 or false

Some variables you can use:

* name: Ring group name
* strategy: ring strategy to use: [ ringall | ringall-prim | hunt | hunt-prim | memoryhunt | memoryhunt-prim | firstavailable | firstnotonphone ]
* ring_time: Number of seconds to ring group (maximum 300 seconds)
* extension_list: array containing list of extension numbers

Variables should be sent in JSON format, with the header application/json

*Example*

>curl -v -k -X POST -d '{"name":"Sales","strategy":"ringall","ring_time":"120","extension_list":["200","201"]}' -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/extensions

*Return*

HTTP Status:   HTTP/1.1 201 Created  
HTTP Location header: https://localhost/automasapi/ringgroups/{extension}  
(where {extension} is the next available extension number automatically selected by the system )  

*Response*

There is no response body

<a name='ringgroups_insertspecify'></a>
#### CREATE A NEW RING GROUP (specifying extension number)

Send a PUT request to _/automasapi/ringgroups/{extension}_ with the same variables as POST. If {extension} already exists, it will perform an update of data. Remember that variables should be sent in JSON format in the request body.


*Example*

>curl -v -k -X PUT -d '{"name":"Sales","strategy":"ringall","extension_list":["200","201"]}'  -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/ringgrouops/600

*Return*

HTTP Status: HTTP/1.1 200 OK  
HTTP Location header: https://localhost/automasapi/ringgroups/{extension}  
Location is only set if the resource was created instead of updated  

*Response*

There is no response body


<a name='ringgroups_update'></a>
#### UPDATE A RING GROUP

Send a PUT request to _/automasapi/ringgroups/{extension}_ passing the variables you want to update where {extension} already exists on the system, otherwise it will be insert a new one. The following example will change the name for ring group 600 to "NewName":

*Example*

>curl -v -k -X PUT -d '{"name":"NewName"}'  -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/ringgroups/600

*Return*

HTTP Status: HTTP/1.1 200 OK

*Response*

There is no response body


<a name='extensions_delete'></a>
#### DELETE A RING GROUP

Send a DELETE request to */automasapi/ringgroups/{extension},[{more},{extensions}]*

Notice that you can specify one or multiple ring group extensions  separated by comma.

*Example*

Delete ring group 600:

>curl -v -L -k -X DELETE -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/ringgroups/600


Delete ring groups 600 and 610:

>curl -v -L -k -X DELETE -H "Authorization: Bearer $TOKEN" https://localhost/automasapi/ringgroups/600,610

*Return*

HTTP Status: HTTP/1.1 200 OK

*Response*

There is no response body
