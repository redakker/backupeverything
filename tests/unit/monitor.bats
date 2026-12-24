#!/usr/bin/env bats

setup() {
    lib=${APP:-/app/scripts}/lib
    input='[
      {"jobs":[{"name":"docs","enabled":true,"schedule":"0 1 * * *","destination":"/mirror","archive":{"enabled":false}}],
       "timezone":"UTC","mqtt":{"monitoring":{"enabled":true,"instance_id":"one","heartbeat_interval":60},
          "homeassistant":{"discovery_prefix":"ha"}}},
      {"jobs":{"docs":{"last_status":"never_run"}}},{},
      {"docs":"2026-03-02T01:00:00Z"},
      {"docs":{"zone":"UTC","schedule":"0 1 * * *","due":"2026-03-01T01:00:00Z"}},
      {"docs-mirror":{"available":true}}]'
}

@test "missed execution survives downtime, respects grace and requires a complete success" {
    jq -e -L "$lib" 'include "monitor";
      def view: snapshot("2026-03-01T02:00:00Z";1;"1");
      (snapshot("2026-03-01T01:59:59Z";1;"1").jobs.docs.overdue==false) and
      (view | .status.overdue_jobs==1 and .status.health=="critical" and .status.successful_jobs==0) and
      (.[2].docs="running"|view|.jobs.docs.running and .jobs.docs.overdue) and
      (.[1].jobs.docs.last_successful_execution="2026-03-01T01:59:00Z"|view|.jobs.docs.overdue==false) and
      (.[0].jobs[0].enabled=false|view|.jobs.docs.status=="disabled" and .status.overdue_jobs==0) and
      (.[3]={}|view|.jobs.docs.overdue==null and .status.next_execution==null) and
      (.[1]=null | view | .status.failed_jobs==null and .status.statistics_available==false)' <<< "$input"
}

@test "stable read-only entities have independent device identities and valid state templates" {
    jq -e -L "$lib" 'include "monitor"; include "discovery";
      def catalog: .[0].mqtt as $m | snapshot("2026-03-01T02:00:00Z";1;"1") |
         [discovery("backupeverything/v1/"+$m.monitoring.instance_id;$m)];
      catalog as $one | (.[0].mqtt.monitoring.instance_id="two"|catalog) as $two |
      ($one==catalog) and ([$one[],$two[]]| map(.value.unique_id)|unique|length)==88 and
      all($one[]; (.topic|test("^ha/(binary_sensor|sensor)/be_one/")) and
        (.value.value_template|contains("value_json.get")) and
        .value.device.identifiers==["backupeverything:one"] and
        (.value|has("command_topic")|not) and
        (.value.state_topic=="backupeverything/v1/one/heartbeat" or
         .value.availability_topic=="backupeverything/v1/one/heartbeat")) and
      any($one[]; .value.default_entity_id=="binary_sensor.be_one_job_docs_overdue" and .value.device_class=="problem")' <<< "$input"
}

@test "invalid intervals and identifiers are isolated, invalid Discovery leaves monitoring enabled" {
    for changes in '.heartbeat_interval=0' '.heartbeat_interval="60"' '.instance_id="x/#"' '.instance_id=""'; do
        jq ".[0] | .jobs[0].sources=[\"/src\"] | .mqtt.host=\"test\" | .mqtt.enabled=true | .mqtt.monitoring |= ($changes)" <<< "$input" |
          jq -cs --arg tz UTC -f "$lib/config.jq" | jq -e '.mqtt.monitoring.enabled==false and .mqtt.monitoring_warning!=null'
    done
    jq '.[0] | .jobs[0].sources=["/src"] | .mqtt.host="test" | .mqtt.enabled=true |
        .mqtt.homeassistant={enabled:true,discovery_prefix:"x/+"}' <<< "$input" |
        jq -cs --arg tz UTC -f "$lib/config.jq" | jq -e '.mqtt.monitoring.enabled and .mqtt.homeassistant.enabled==false'
}

@test "pull monitoring retains the job topic and identifies the connection without SSH details" {
    jq -e -L "$lib" 'include "monitor";
        .[0].jobs[0] += {direction:"pull",source_connection:"vps"} |
        snapshot("2026-03-01T02:00:00Z";1;"1") |
        [states("backup") | select(.topic=="backup/jobs/docs/state") | .value] |
        length==1 and .[0].direction=="pull" and .[0].source_connection=="vps" and
        .[0].next_execution=="2026-03-02T01:00:00Z"' <<< "$input"
}
