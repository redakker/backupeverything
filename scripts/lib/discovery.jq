# [field, measurement kind, optional diagnostic category]
def instance_fields: [
  ["online","connectivity"],["health"],["version",null,true],["instance_id",null,true],
  ["uptime_seconds","duration",true],["updated_at","timestamp",true],["configuration_valid","bool",true],
  ["total_jobs","number"],["enabled_jobs","number"],["disabled_jobs","number"],
  ["running_jobs","number"],["successful_jobs","number"],["failed_jobs","number"],["overdue_jobs","number"],
  ["last_execution","timestamp"],["next_execution","timestamp"],["total_backup_size_bytes","bytes"],
  ["successful_executions","counter"],["failed_executions","counter"]];
def job_fields: [
  ["enabled","bool"],["status"],["running","running"],["overdue","problem"],
  ["last_execution","timestamp"],["last_successful_execution","timestamp"],["last_failed_execution","timestamp"],
  ["next_execution","timestamp"],["last_duration_seconds","duration"],["last_backup_size_bytes","bytes"],
  ["last_transferred_bytes","bytes"],["last_transferred_files","number"],["backup_count","number"],
  ["last_exit_code",null,true],["last_error"],["successful_executions","counter"],["failed_executions","counter"],
  ["schedule",null,true]];
def disk_fields: [
  ["available","connectivity"],["capacity_bytes","bytes"],["free_bytes","bytes"],["used_bytes","bytes"],
  ["usage_percent","percent"],["low_space","problem"],["backup_size_bytes","bytes"]];

def metadata($kind):
  if $kind=="bytes" then {device_class:"data_size",unit_of_measurement:"B",state_class:"measurement"}
  elif $kind=="duration" then {device_class:"duration",unit_of_measurement:"s",state_class:"measurement"}
  elif $kind=="percent" then {unit_of_measurement:"%",state_class:"measurement",icon:"mdi:harddisk"}
  elif $kind=="timestamp" then {device_class:"timestamp"}
  elif $kind=="number" then {state_class:"measurement"}
  elif $kind=="counter" then {state_class:"total_increasing"}
  elif $kind==null then {icon:"mdi:backup-restore"}
  else {payload_on:"True",payload_off:"False"} +
      (if $kind=="bool" then {} else {device_class:$kind} end) end;

def slug: ascii_downcase | gsub("[-_]+";"_") | sub("_$";"");
def discovery($root;$mqtt):
  $mqtt.monitoring.instance_id as $id | ("be_"+$id) as $node |
  {identifiers:["backupeverything:"+$id],name:("BackupEverything "+$id),
    manufacturer:"BackupEverything",model:"Backup service",sw_version:.status.version} as $device |
  ({group:"",topic:($root+"/status"),fields:instance_fields},
   (.jobs|keys[]|{group:("job_"+.+"_"),topic:($root+"/jobs/"+.+"/state"),fields:job_fields}),
   (.storage|keys[]|{group:("storage_"+.+"_"),topic:($root+"/storage/"+.+"/state"),fields:disk_fields})) as $g |
  $g.fields[] | .[0] as $key | metadata(.[1]) as $meta |
  (if $meta.payload_on then "binary_sensor" else "sensor" end) as $domain |
  ($g.group+$key) as $object |
  {topic:([$mqtt.homeassistant.discovery_prefix,$domain,$node,$object,"config"]|join("/")),
   value:($meta + {device:$device,name:($object|gsub("_";" ")),
     unique_id:("backupeverything:"+$id+":"+$g.group+":"+$key),
     default_entity_id:($domain+"."+(($node+"_"+$object)|slug)),
     qos:1,expire_after:(3*$mqtt.monitoring.heartbeat_interval),
     state_topic:(if ($key|IN("online","updated_at")) then $root+"/heartbeat" else $g.topic end),
     value_template:("{{ value_json.get('"+$key+"') }}")}
     + (if .[2] then {entity_category:"diagnostic"} else {} end)
     + (if $key=="online" then {} else
       {availability_topic:($root+"/heartbeat"),
        availability_template:"{{ 'online' if value_json.online else 'offline' }}"} end))};
