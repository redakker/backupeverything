# Inputs are the validated configuration, checked statistics, current reports,
# the scheduler forecast, the prior obligations and local storage measurements.
def destinations:
  .jobs[] | .name as $job |
  {id:($job+"-mirror"),path:.destination,reserve:.sync.min_free_space_mb,required_mount,sentinel,force},
  (.archive | select(.enabled and .directory) |
    {id:($job+"-archive"),path:.directory,reserve:.min_free_space_mb,required_mount,sentinel,force,owner:$job}),
  (.copies[]? | select(.destination|startswith("/")) |
    {id:"\($job|length)-\($job)-\(.name)-copy",path:.destination,reserve:.min_free_space_mb,required_mount,sentinel,force,owner:$job});

def obligation($job;$zone;$old;$success;$next):
  if $job.enabled|not then null
  elif $old.schedule==$job.schedule and $old.zone==$zone and $old.due!=null and
       ($success==null or $old.due>$success) then $old
  elif $next!=null then {schedule:$job.schedule,zone:$zone,due:$next}
  else null end;

def snapshot($at;$uptime;$version):
  . as [$config,$stats,$reports,$forecast,$prior,$storage] |
  ($config.jobs | map(. as $j | .name as $id |
    $stats.jobs[$id] as $s | $reports[$id] as $r |
    (if .enabled then $forecast[$id] else null end) as $next |
    obligation($j;$config.timezone;$prior[$id];$s.last_successful_execution;$next) as $deadline |
    (.enabled and $r=="running") as $running |
    {key:$id,value:($s + {updated_at:$at,enabled,schedule,direction,source_connection,running:$running,next_execution:$next,
      status:(if .enabled|not then "disabled" elif $running then "running"
        elif $r=="interrupted" then "interrupted" else $s.last_status // $r // "unknown" end),
      overdue:(if .enabled|not then false elif $deadline==null or $next==null or $s==null then null
        else (($at|fromdateiso8601) >= (($deadline.due|fromdateiso8601)+3600)) end),
      backup_count:$storage[$id+"-archive"].count,deadline:$deadline})}
    ) | from_entries) as $jobs |
  ([$jobs[]|select(.enabled)]) as $active |
  ([$config | .jobs |= map(select(.enabled)) | destinations | $storage[.id]]) as $disks |
  ($config.mqtt.monitoring.instance_id) as $id |
  {deadlines:($jobs|map_values(.deadline)),jobs:($jobs|map_values(del(.deadline))),
   storage:($storage|map_values(del(.count)+{updated_at:$at})),
   status:({instance_id:$id,version:$version,uptime_seconds:$uptime,updated_at:$at,
     configuration_valid:true,statistics_available:($stats!=null),
     total_jobs:($jobs|length),enabled_jobs:($active|length),disabled_jobs:(($jobs|length)-($active|length)),
     running_jobs:([$active[]|select(.running)]|length),
     successful_jobs:(if $stats then [$active[]|select(.last_status=="success")]|length else null end),
     failed_jobs:(if $stats then [$active[]|select(.last_status|IN("failed","partial","interrupted"))]|length else null end),
     overdue_jobs:(if all($active[];.overdue!=null) then [$active[]|select(.overdue)]|length else null end),
     last_execution:([$active[].last_execution]|max),
     next_execution:(if all($active[];.next_execution!=null) then [$active[].next_execution]|min else null end),
     total_backup_size_bytes:(if ($active|length)>0 and all($active[];.last_backup_size_bytes!=null)
        then [$active[].last_backup_size_bytes]|add else null end),
     successful_executions:$stats.instance.successful_executions,failed_executions:$stats.instance.failed_executions}
    | .health=(if .failed_jobs>0 or any($active[];.overdue or (.status|IN("failed","partial","interrupted"))) or
                    any($disks[];.available==false) then "critical"
               elif any($disks[];.low_space) then "warning"
               elif .enabled_jobs==0 or .overdue_jobs==null or (.statistics_available|not) or
                    any($disks[];.available==null) then "unknown"
               elif .successful_jobs!=.enabled_jobs then "warning" else "healthy" end))};

def states($root):
  {topic:($root+"/status"),value:.status},
  (.jobs|to_entries[] | {topic:($root+"/jobs/"+.key+"/state"),value}),
  (.storage|to_entries[] | {topic:($root+"/storage/"+.key+"/state"),value});
