def counters: {total_executions:0, successful_executions:0, failed_executions:0};
def empty_job: counters + {
  last_execution:null, last_successful_execution:null, last_failed_execution:null,
  last_duration_seconds:null, last_backup_size_bytes:null, last_transferred_bytes:null,
  last_transferred_files:null, last_exit_code:null, last_status:"never_run", last_error:null
};
def fresh($at): {schema_version:1,created_at:$at,updated_at:$at,instance:counters,jobs:{}};
def natural: type=="number" and .>=0 and .<=9007199254740991 and floor==.;
def utc: type=="string" and length==20 and (fromdateiso8601|todateiso8601)==.;
def known_error:
  IN("ARCHIVE_FAILED","ARCHIVE_VERIFICATION_FAILED","COPY_FAILED","DESTINATION_NOT_FOUND",
     "DESTINATION_NOT_MOUNTED","DESTINATION_NOT_WRITABLE","INSUFFICIENT_SPACE","INTERNAL_ERROR",
     "JOB_INTERRUPTED","MOUNT_NOT_AVAILABLE","RETENTION_FAILED","RSYNC_FAILED","SOURCE_NOT_FOUND",
     "SOURCE_NOT_MOUNTED","REMOTE_UNREACHABLE","PRE_COMMAND_FAILED","POST_COMMAND_FAILED","COMMAND_TIMEOUT");
def valid_job:
  keys==(empty_job|keys) and
  all(.total_executions,.successful_executions,.failed_executions; natural) and
  .total_executions==.successful_executions+.failed_executions and
  all(.last_duration_seconds,.last_backup_size_bytes,.last_transferred_bytes,.last_transferred_files;
      .==null or natural) and
  all(.last_execution,.last_successful_execution,.last_failed_execution; .==null or utc) and
  ((.last_successful_execution==null)==(.successful_executions==0)) and
  ((.last_failed_execution==null)==(.failed_executions==0)) and
  (if .total_executions==0 then .==empty_job
   elif .last_status=="success" then .last_execution!=null and .last_execution==.last_successful_execution
       and .last_exit_code==0 and .last_error==null
   else .last_execution!=null and .last_execution==.last_failed_execution and (.last_error|known_error) and
      ((.last_status=="failed" and .last_exit_code==1) or
       (.last_status=="partial" and .last_exit_code==3) or
       (.last_status=="interrupted" and .last_error=="JOB_INTERRUPTED" and (.last_exit_code|IN(null,130,143)))) end);
def totals:
  reduce .jobs[] as $j (counters; .total_executions+=$j.total_executions |
     .successful_executions+=$j.successful_executions | .failed_executions+=$j.failed_executions);
def valid_statistics:
  keys==(fresh(null)|keys) and .schema_version==1 and (.created_at|utc) and (.updated_at|utc) and
  (.jobs|type=="object" and all(keys[]; test("^[A-Za-z0-9][A-Za-z0-9_-]{0,62}\\z")) and all(.[];valid_job))
  and .instance==totals and all(.instance[];natural);
def checked: try (fromjson | if valid_statistics then . else null end) catch null;

def record($r;$at):
  .total_executions+=1 | .last_execution=$at |
  .last_duration_seconds=$r.duration_seconds | .last_backup_size_bytes=$r.archive_size_bytes |
  .last_transferred_bytes=$r.bytes | .last_transferred_files=$r.files |
  .last_status=$r.status |
  if $r.status=="success" then
    .successful_executions+=1 | .last_successful_execution=$at | .last_error=null | .last_exit_code=0
  else
    .failed_executions+=1 | .last_failed_execution=$at |
    .last_error=($r.errors[0].code | if known_error then . else "INTERNAL_ERROR" end) |
    if any($r.errors[]; .code=="JOB_INTERRUPTED") then
      .last_status="interrupted" | .last_error="JOB_INTERRUPTED" | .last_exit_code=$r.signal
    else .last_exit_code=(if $r.status=="partial" then 3 else 1 end) end
  end;

def update($names;$report;$at):
  (. // fresh($at)) | .jobs as $old |
  .jobs=($names | map({key:.,value:($old[.] // empty_job)}) | from_entries) |
  if $report then .jobs[$report.job] |= record($report;$at) else . end |
  .instance=totals | .updated_at=$at;
