def fail($field; $reason): error($field + ": " + $reason);
def object($field; $keys):
  if type != "object" then fail($field; "expected a mapping")
  else (keys_unsorted - $keys) as $unknown
  | if $unknown == [] then . else fail($field + "." + $unknown[0]; "unknown field") end end;
def field($where; $key; check):
  if has($key) then .[$key] |= check else . end;
def check($field; condition; $reason): if condition then . else fail($field; $reason) end;
def clean: type == "string" and length > 0 and (explode | all(. >= 32 and . != 127));
def string($field): check($field; clean; "expected a nonempty string without control characters");
def boolean($field): check($field; type == "boolean"; "expected a boolean");
def integer($field; $min; $max):
  check($field; type == "number" and floor == . and . >= $min and . <= $max;
    "expected an integer from \($min) to \($max)");
def schedule($field):
  check($field; type == "string"; "expected a standard five-field cron expression")
  | gsub("[ \t]+"; " ") | sub("^ "; "") | sub(" $"; "")
  | check($field; clean and test(
      "^[0-9*/,-]+ [0-9*/,-]+ [0-9*/,-]+ ([0-9*/,-]|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)+ ([0-9*/,-]|sun|mon|tue|wed|thu|fri|sat)+$";
      "i"); "expected a standard five-field cron expression");
def enum($field; $options):
  check($field; IN($options[]); "expected one of: " + ($options | join(", ")));
def identifier($field):
  check($field; clean and test("^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$");
    "use 1–63 ASCII letters, digits, underscores or hyphens, beginning with a letter or digit");
def path($field):
  check($field; clean and startswith("/") and (split("/") | all(. != "." and . != ".."));
    "expected an absolute host path without . or .. segments")
  | split("/") | map(select(length > 0)) | "/" + join("/");
def data_path($field): path($field) | check($field; . != "/"; "the filesystem root is unsafe here");
def env($field):
  check($field; clean and test("^[A-Za-z_][A-Za-z0-9_]*$"); "expected an environment variable name");
def list($field; item): check($field; type == "array"; "expected a list") | map(item);
def within($path; $root): $root == "/" or $path == $root or ($path | startswith($root + "/"));
def overlap($a; $b): within($a; $b) or within($b; $a);
def duplicate($field):
  group_by(.) | map(select(length > 1)) | if length > 0 then fail($field; "duplicate value " + .[0][0]) else empty end;

def mount_fields($f):
  field($f; "required_mount"; path($f + ".required_mount"))
  | field($f; "sentinel"; object($f + ".sentinel"; ["path","value"])
    | .path |= data_path($f + ".sentinel.path") | .value |= string($f + ".sentinel.value"));
def mount_rules($f; $destination):
  .required_mount as $mount | .sentinel.path as $marker
  | check($f + ".required_mount"; $mount == null or within($destination; $mount);
      "must contain the configured path")
  | check($f + ".sentinel.path"; $marker == null or $mount == null or within($marker; $mount);
      "must be inside required_mount");
def source($f):
  if type == "string" then {path: .} else . end
  | object($f; ["path","required_mount","sentinel"])
  | .path |= data_path($f + ".path")
  | mount_fields($f) | mount_rules($f; .path);
def hook($f):
  if type == "string" then {command: .} else . end
  | object($f; ["command","timeout_seconds","continue_on_error","run_on"])
  | field($f; "run_on"; enum($f + ".run_on"; ["source","destination"]))
  | .command |= check($f + ".command"; type == "string" and length > 0 and (explode | all(. != 0));
      "expected nonempty shell text without NUL")
  | field($f; "timeout_seconds"; integer($f + ".timeout_seconds"; 1; 86400))
  | field($f; "continue_on_error"; boolean($f + ".continue_on_error"))
  | {timeout_seconds:300,continue_on_error:false} + .;
def ipv4:
  split(".") | length==4 and all(.[]; test("^[0-9]{1,3}$") and tonumber<=255);
def ssh_host:
  if contains(":") then
    # IPv6 literals are unbracketed in YAML. A trailing IPv4 address occupies two groups.
    (if (split(":")|last|ipv4) then sub("[0-9.]+$";"0:0") else . end)
    | (test(":::|^:[^:]|[^:]:$")|not) and
      (split("::") as $parts | [split(":")[]|select(.!="")] as $groups |
       all($groups[]; test("^[a-fA-F0-9]{1,4}$")) and
       (if ($parts|length)==1 then ($groups|length)==8
        else ($parts|length)==2 and ($groups|length)<8 end))
  elif test("^[0-9]+([.][0-9]+){3}$") then ipv4
  else length<=254 and (sub("[.]$";"") | split(".") |
    length>0 and all(.[]; test("^[A-Za-z0-9]([A-Za-z0-9_-]{0,61}[A-Za-z0-9])?$"))) end;
def ssh_connections:
  check("ssh_connections"; type=="object"; "expected a mapping")
  | with_entries(
      .key |= identifier("ssh_connections name")
      | ("ssh_connections." + .key) as $f
      | .value |= (object($f; ["host","username","port"])
        | .host |= check($f+".host"; clean and ssh_host; "expected a hostname or IP address")
        | .username |= check($f+".username"; clean and test("^[A-Za-z0-9_][A-Za-z0-9_.-]*$"); "invalid SSH username")
        | {port:22} + . | .port |= integer($f+".port";1;65535)));
def ssh_timeouts($f):
  field($f; "connect_timeout_seconds"; integer($f + ".connect_timeout_seconds"; 1; 300))
  | field($f; "transfer_timeout_seconds"; integer($f + ".transfer_timeout_seconds"; 1; 86400));
def ssh_defaults: {connect_timeout_seconds:10,transfer_timeout_seconds:3600};
def remote_host($server):
  $server.username+"@"+($server.host | if contains(":") then "["+.+"]" else . end);
def copy($f):
  object($f; ["name","connection","destination","compress","force","required_mount","sentinel","retention_count",
               "min_free_space_mb","connect_timeout_seconds","transfer_timeout_seconds"])
  | .name |= identifier($f + ".name")
  | field($f; "connection"; identifier($f + ".connection"))
  | .destination |= string($f + ".destination")
  | field($f; "compress"; boolean($f + ".compress"))
  | field($f; "force"; boolean($f + ".force"))
  | mount_fields($f)
  | field($f; "retention_count"; integer($f + ".retention_count"; 0; 100000))
  | field($f; "min_free_space_mb"; integer($f + ".min_free_space_mb"; 0; 1000000000))
  | ssh_timeouts($f)
  | if .connection==null and (.destination | startswith("/")) then
      .destination |= data_path($f + ".destination")
      | check($f + ".compress"; has("compress") | not; "compression selection applies only to SSH copies")
      | check($f; (has("connect_timeout_seconds") or has("transfer_timeout_seconds")) | not;
          "SSH timeouts apply only to remote copies")
      | mount_rules($f; .destination)
    else
      if .connection then
        .destination |= (check($f+".destination"; test("^/[A-Za-z0-9_./-]+$");
          "with connection, use only a shell-safe absolute remote path without user@host:")
          | data_path($f+".destination"))
      else
        check($f + ".destination";
          .destination | test("^[A-Za-z0-9_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*:/[A-Za-z0-9_./-]+$");
          "expected user@host:/absolute/path using shell-safe ASCII path characters")
        | (.destination | split(":")) as $remote
        | .destination = ($remote[0] + ":" + ($remote[1] | data_path($f + ".destination")))
      end
      | check($f; (has("required_mount") or has("sentinel")) | not; "mount checks apply only to local copies")
      | check($f + ".force"; has("force") | not; "destination creation applies only to local copies")
      | ssh_defaults + {compress:true} + .
    end
  | {retention_count:5} + .;
# Only the validated snapshot uses rsync's remote syntax. Keep editor drafts sparse.
def resolve_copies($connections; $f):
  field($f; "copies"; map(if .connection then
    ($connections[.connection] // fail($f+".copies[].connection"; "unknown SSH connection " + .connection)) as $server
    | .destination = (remote_host($server)+":"+.destination)
    else . end));
def sync($f):
  object($f; ["delete","min_free_space_mb","hardlinks","acls","xattrs"])
  | field($f; "delete"; boolean($f + ".delete"))
  | field($f; "hardlinks"; boolean($f + ".hardlinks"))
  | field($f; "acls"; boolean($f + ".acls"))
  | field($f; "xattrs"; boolean($f + ".xattrs"))
  | field($f; "min_free_space_mb"; integer($f + ".min_free_space_mb"; 0; 1000000000));
def archive($f):
  object($f; ["enabled","directory","force","format","retention_count","min_free_space_mb","required_mount","sentinel"])
  | field($f; "enabled"; boolean($f + ".enabled"))
  | field($f; "directory"; data_path($f + ".directory"))
  | field($f; "force"; boolean($f + ".force"))
  | field($f; "format"; enum($f + ".format"; ["tar.gz"]))
  | field($f; "retention_count"; integer($f + ".retention_count"; 0; 100000))
  | field($f; "min_free_space_mb"; integer($f + ".min_free_space_mb"; 0; 1000000000))
  | mount_fields($f);
def job_fields:
  ["enabled","preserve_path","run_on_startup","sync","archive","exclude","pre_commands","post_commands",
   "copies","required_mount","sentinel"];
def options($f):
  field($f; "enabled"; boolean($f + ".enabled"))
  | field($f; "preserve_path"; boolean($f + ".preserve_path"))
  | field($f; "run_on_startup"; boolean($f + ".run_on_startup"))
  | field($f; "sync"; sync($f + ".sync"))
  | field($f; "archive"; archive($f + ".archive"))
  | field($f; "exclude"; list($f + ".exclude"; string($f + ".exclude[]")))
  | field($f; "pre_commands"; list($f + ".pre_commands"; hook($f + ".pre_commands[]")))
  | field($f; "post_commands"; list($f + ".post_commands"; hook($f + ".post_commands[]")))
  | field($f; "copies"; list($f + ".copies"; copy($f + ".copies[]")))
  | mount_fields($f);

def derive_archive:
  . as $job
  | .copies |= map(.min_free_space_mb //= $job.sync.min_free_space_mb)
  # An SSH copy must never implicitly opt the job into host archive storage.
  | if .archive.enabled and (.archive.directory != null or all(.copies[]; .connection==null and ((.destination // "") | startswith("/")))) then
      .archive |= (.directory //= ($job.destination + ".archives/" + $job.name)
                   | .min_free_space_mb //= $job.sync.min_free_space_mb)
    else . end;

def remote_copy: .connection!=null or ((.destination // "") | startswith("/") | not);
def direction:
  if .source_connection then "pull" elif any(.copies[]; remote_copy) then "push" else "local" end;
def endpoints($connections; $f):
  .direction = direction
  | if .direction=="pull" then
      .source_connection as $id
      | check($f+".source_connection"; $connections[$id]!=null; "unknown SSH connection "+$id)
      | .source_host=remote_host($connections[$id])
      | check($f+".copies"; all(.copies[]; remote_copy|not);
          "remote-to-remote backups are unsupported. Remove SSH copies or override inherited copies with []")
      | check($f+".sources"; all(.sources[]; .required_mount==null and .sentinel==null);
          "required_mount and sentinel apply only to local sources")
      # --protect-args bypasses the remote shell, but rsync still expands source globs.
      | check($f+".sources"; all(.sources[].path; test("[*?\\[\\\\]")|not);
          "use literal remote directories without rsync wildcards or backslashes")
      | ssh_timeouts($f) | ssh_defaults + .
    else
      check($f; (has("connect_timeout_seconds") or has("transfer_timeout_seconds"))|not;
          "job SSH timeouts require source_connection")
      | check($f+".copies"; ([.copies[]|select(remote_copy)]|length)<=1 or
          all(.pre_commands[],.post_commands[]; .run_on!="destination");
          "destination commands require one unambiguous SSH copy. Split the push job or omit run_on")
    end;

def job($defaults; $connections):
  ("jobs[" + (if type == "object" and (.name | clean) then .name else "?" end) + "]") as $f
  | object($f; job_fields + ["name","schedule","sources","destination","force","source_connection",
                              "connect_timeout_seconds","transfer_timeout_seconds"])
  | field($f; "source_connection"; identifier($f+".source_connection"))
  | .name |= identifier($f + ".name")
  | .schedule |= schedule($f + ".schedule")
  | .sources |= (list($f + ".sources"; source($f + ".sources[]"))
                 | check($f + ".sources"; length > 0; "at least one source is required"))
  | .destination |= data_path($f + ".destination")
  | field($f; "force"; boolean($f + ".force"))
  | options($f) | resolve_copies($connections; $f) | $defaults * . | endpoints($connections; $f)
  | . as $job
  | .sources |= map(. + {target: (if $job.preserve_path then .path[1:] else (.path | split("/") | last) end)})
  | .sources as $sources
  | ([.sources[].target] | duplicate($f + ".sources")) // .
  | ([.copies[].name] | duplicate($f + ".copies")) // .
  | check($f + ".sources"; all(range(0; $sources|length); . as $i |
      all(range($i+1; $sources|length); overlap($sources[$i].path; $sources[.].path) | not));
      "source paths overlap")
  | mount_rules($f; .destination)
  | check($f + ".copies"; .archive.enabled or all(.copies[]; .destination | startswith("/") | not);
      "local copies require archive.enabled")
  | derive_archive
  | if .archive.enabled and .archive.directory then .archive |= mount_rules($f + ".archive"; .directory) else . end;

def monitoring_defaults: {enabled:false,heartbeat_interval:60};
def discovery_defaults: {enabled:false,discovery_prefix:"homeassistant"};
def mqtt_defaults:
  ({enabled:false,retain:true,qos:1,timeout_seconds:5,attempts:2,tls:{enabled:false},
    monitoring:monitoring_defaults,homeassistant:discovery_defaults} * .)
  | .port //= (if .tls.enabled then 8883 else 1883 end);

def monitoring:
  .monitoring |= (object("mqtt.monitoring"; ["enabled","heartbeat_interval","instance_id"])
    | .enabled |= boolean("mqtt.monitoring.enabled")
    | .heartbeat_interval |= integer("mqtt.monitoring.heartbeat_interval";10;3600)
    | field("";"instance_id";identifier("mqtt.monitoring.instance_id")))
  | check("mqtt.monitoring"; (.monitoring.enabled|not) or (.enabled and .monitoring.instance_id!=null);
      "requires mqtt.enabled and a stable instance_id")
  | check("mqtt.monitoring"; (.monitoring.enabled|not) or .topic!=("backupeverything/v1/"+.monitoring.instance_id);
      "choose a separate mqtt.topic for notifications");
def discovery:
  .homeassistant |= (object("mqtt.homeassistant"; ["enabled","discovery_prefix"])
    | .enabled |= boolean("mqtt.homeassistant.enabled")
    | .discovery_prefix |= identifier("mqtt.homeassistant.discovery_prefix"))
  | check("mqtt.homeassistant"; (.homeassistant.enabled|not) or .monitoring.enabled;
      "requires mqtt.monitoring.enabled");
def optional_consumers:
  . as $raw
  # Materialize each result so jq 1.6 cannot catch an error from a later filter.
  | [try monitoring catch
      if $ARGS.named.inspect=="mqtt" then error(.) else
        . as $reason | $raw | .monitoring=monitoring_defaults | .monitoring_warning=$reason end][0]
  | . as $checked
  | [try discovery catch
      if $ARGS.named.inspect=="mqtt" then error(.) else
        . as $reason | $checked | .homeassistant=discovery_defaults | .discovery_warning=$reason end][0];

def mqtt:
  object("mqtt"; ["enabled","host","port","username_env","password_env","username_file","password_file",
                  "topic","retain","qos","timeout_seconds","attempts","tls","monitoring","homeassistant"])
  | field("mqtt"; "enabled"; boolean("mqtt.enabled"))
  | field("mqtt"; "host"; check("mqtt.host"; clean and test("^[A-Za-z0-9_:][A-Za-z0-9_.:-]*$"); "invalid broker hostname or IP address"))
  | field("mqtt"; "port"; integer("mqtt.port"; 1; 65535))
  | field("mqtt"; "username_env"; env("mqtt.username_env"))
  | field("mqtt"; "password_env"; env("mqtt.password_env"))
  | field("mqtt"; "username_file"; data_path("mqtt.username_file"))
  | field("mqtt"; "password_file"; data_path("mqtt.password_file"))
  | field("mqtt"; "topic"; check("mqtt.topic"; clean and (test("[+#]|/$") | not); "invalid MQTT topic prefix"))
  | field("mqtt"; "retain"; boolean("mqtt.retain"))
  | field("mqtt"; "qos"; integer("mqtt.qos"; 0; 2))
  | field("mqtt"; "timeout_seconds"; integer("mqtt.timeout_seconds"; 1; 60))
  | field("mqtt"; "attempts"; integer("mqtt.attempts"; 1; 5))
  | field("mqtt"; "tls"; object("mqtt.tls"; ["enabled","ca_file"])
    | field("mqtt.tls"; "enabled"; boolean("mqtt.tls.enabled"))
    | field("mqtt.tls"; "ca_file"; data_path("mqtt.tls.ca_file")))
  | mqtt_defaults
  | optional_consumers
  | check("mqtt.host"; (.enabled | not) or has("host"); "required when MQTT is enabled")
  | check("mqtt.username_env"; (has("username_env") and has("username_file")) | not; "choose one username source")
  | check("mqtt.password_env"; (has("password_env") and has("password_file")) | not; "choose one password source")
  | check("mqtt.password_env"; (has("password_env") or has("password_file") | not) or
          has("username_env") or has("username_file"); "password authentication requires a username")
  | check("mqtt.port"; .port != 8883 or .tls.enabled; "port 8883 requires mqtt.tls.enabled")
  | check("mqtt.tls.ca_file"; .tls.enabled or (.tls | has("ca_file") | not); "requires mqtt.tls.enabled");

def local_write($job; $field; $path): {job:$job,field:$field,path:$path,write:true};
def paths:
  .ssh_connections as $connections |
  [.jobs[] | .name as $job |
    local_write($job; "destination"; .destination),
    (if .archive.enabled and .archive.directory then local_write($job; "archive.directory"; .archive.directory) else empty end),
    (.copies[] | . as $copy | local_write($job; ("copies[" + .name + "].destination"); .destination)
      | if $copy.connection then .port=$connections[$copy.connection].port else . end),
    (.source_connection as $id | .sources[] | {job:$job,field:"sources",path:.path,write:false}
      | if $id then $connections[$id] as $server
        | .path=(remote_host($server)+":"+.path) | .port=$server.port else . end),
    ([.sentinel.path, .archive.sentinel.path, .copies[].sentinel.path, .sources[].sentinel.path][] |
      select(. != null) | {job:$job,field:"sentinel.path",path:.,write:false})
  ] + [.logging | if has("directory") then local_write(""; "logging.directory"; .directory) else empty end];
# A push account may be able to write to another user's pull source.
# Preserve the legacy comparison for pairs of copy destinations.
def same_remote($a; $b; $left; $right):
  ($a.port//22)==($b.port//22) and
  (if $a.write and $b.write then $left==$right
   else ($left|split("@")|last|ascii_downcase)==($right|split("@")|last|ascii_downcase) end);
def validate_conflicts:
  paths as $paths
  | reduce range(0; $paths|length) as $i (.;
      reduce range($i+1; $paths|length) as $j (.;
        $paths[$i] as $a | $paths[$j] as $b
        | ($a.path | split(":/")) as $ap | ($b.path | split(":/")) as $bp
        | if ($a.write or $b.write)
             and (if ($a.path | startswith("/")) and ($b.path | startswith("/"))
                  then overlap($a.path; $b.path)
                  elif ($a.path|startswith("/")|not) and ($b.path|startswith("/")|not) and
                       same_remote($a; $b; $ap[0]; $bp[0])
                  then overlap("/"+($ap[1:]|join(":/")); "/"+($bp[1:]|join(":/")))
                  else false end)
          then fail(($a.job + " " + $a.field); $a.path + " overlaps " + $b.job + " " + $b.field + " " + $b.path)
          else . end));

def root_defaults:
  # Keep unnamed installations on their existing MQTT topic when the display label changes.
  (if has("name") then {} else {topic:"/backup/docker-backup"} end) as $mqtt
  | ({
    name:"backup-everything",scheduler:{parallel_jobs:false},
    logging:{retention_days:10,level:"info"},mqtt:$mqtt,
    defaults:{enabled:true,preserve_path:true,run_on_startup:false,exclude:[],pre_commands:[],post_commands:[],copies:[],
              sync:{delete:false,min_free_space_mb:1024,hardlinks:false,acls:false,xattrs:false},
              archive:{enabled:false,format:"tar.gz",retention_count:5}}
  } * .)
  | .timezone //= (if $tz == "" then "UTC" else $tz end);
def topic_default: . as $root | .mqtt.topic //= ("/backup/" + $root.name);

# Read-only hints for incomplete forms. Only the normal, unparameterized
# validation path below can produce a runtime configuration with paths.
if $ARGS.named.inspect == "draft" then
  .[0] | root_defaults | .mqtt |= mqtt_defaults | topic_default
  | .defaults |= (. as $raw | try options("defaults") catch $raw)
  | .jobs |= map(. as $raw | try options("job") catch $raw)
  | .defaults as $defaults | .jobs |= map($defaults * . | derive_archive | .direction=direction)
elif $ARGS.named.inspect == "schedule" then .[0] | schedule("schedule")
elif $ARGS.named.inspect == "mqtt" then .[0] | mqtt
elif $ARGS.named.inspect == "copy" then .[0] | copy("copy")
elif $ARGS.named.inspect == "ssh_connections" then .[0] | ssh_connections
else
check("configuration"; length == 1; "expected exactly one YAML document") | .[0]
| object("configuration"; ["name","timezone","scheduler","logging","mqtt","ssh_connections","defaults","jobs"])
| field("configuration"; "name"; identifier("name"))
| field("configuration"; "timezone";
    check("timezone"; clean and test("^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$"); "expected an IANA timezone name"))
| field("configuration"; "scheduler"; object("scheduler"; ["parallel_jobs"])
  | field("scheduler"; "parallel_jobs"; boolean("scheduler.parallel_jobs")))
| field("configuration"; "logging"; object("logging"; ["directory","retention_days","level"])
  | field("logging"; "directory"; data_path("logging.directory"))
  | field("logging"; "retention_days"; integer("logging.retention_days"; 0; 36500))
  | field("logging"; "level"; if type == "string" then ascii_downcase else . end
    | enum("logging.level"; ["debug","info","warn","error"])))
| field("configuration"; "ssh_connections"; ssh_connections)
| .ssh_connections as $connections
| field("configuration"; "defaults"; object("defaults"; job_fields) | options("defaults") | resolve_copies($connections; "defaults"))
| root_defaults
| . as $root
| .mqtt |= mqtt | topic_default
| .jobs |= (list("jobs"; job($root.defaults; $connections)) | check("jobs"; length > 0; "at least one job is required"))
| ([.jobs[].name] | duplicate("jobs.name")) // .
| validate_conflicts
| . + {paths:paths}
| del(.defaults)
end
