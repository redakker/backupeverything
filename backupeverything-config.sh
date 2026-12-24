#!/usr/bin/env bash
# jq filters passed to change use jq variables, never shell expansion.
# shellcheck disable=SC2016
# Interactive configuration editor. The job runner is never sourced.
set +x
set -uo pipefail
umask 077

usage() {
    cat <<'HELP'
Usage: backup-config [--config FILE] [--no-color] [--help]
       ./backupeverything-config.sh [--config FILE] [--no-color]
Edit config.yaml beside the script or /config/config.yaml in the image.
Use docker compose run --rm configurator for a published deployment.
Enter keeps a value. :b goes back, :c cancels, :u unsets, :i inherits.
Exit codes: 0 normal, 1 input/file error, 2 usage, 3 backend, 130/143 signals.
HELP
}

init_ui() {
    cyan='' title='' green='' yellow='' orange='' red='' white='' dim='' reset=
    if [[ -t 1 && -t 0 && ${TERM:-dumb} != dumb && ! -v NO_COLOR && $color == yes ]]; then
        cyan=$'\e[36m' title=$'\e[96m' green=$'\e[32m' yellow=$'\e[33m'
        red=$'\e[31m' white=$'\e[97m' dim=$'\e[2;37m' reset=$'\e[0m'
        orange=$yellow
        [[ $TERM == *256color* || ${COLORTERM:-} == truecolor ]] && orange=$'\e[38;5;208m'
    fi
    local size=${COLUMNS:-}
    if [[ ! $size && -t 1 ]]; then
        size=$(stty size 2>/dev/null) || size=
        size=${size##* }
    fi
    [[ $size =~ ^[1-9][0-9]?$ && $size -le 62 ]] || size=62
    printf -v rule '%*s' "$size" ''
    rule=${rule// /-}
}
ui_section() { printf '\n%s%s\n%s %s\n%s%s%s\n' "$dim" "$rule" "$title" "$1" "$dim" "$rule" "$reset"; }
ui_success() { printf '%s[SUCCESS] %s%s\n' "$green" "$*" "$reset"; }
ui_warning() { printf '%s[WARNING] %s%s\n' "$orange" "$*" "$reset"; }
ui_info() { printf '%s[INFO] %s%s\n' "$cyan" "$*" "$reset"; }
ui_error() { printf '%s[ERROR] %s%s\n' "$red" "$*" "$reset" >&2; }
fail() { ui_error "$1"; exit "${2:-1}"; }
option() { printf ' %s%3s.%s %s\n' "$white" "$1" "$reset" "$2"; }
prompt() {
    printf '%s%s%s ' "$yellow" "$1" "$reset"
    IFS= read -r answer || { printf '\n'; fail "End of input. Unsaved changes discarded."; }
    [[ -t 0 && -t 1 ]] || printf '\n'
}
confirm() {
    while :; do
        prompt "$1 [y/N]"
        case $answer in
            y|Y|yes|YES) return 0 ;;
            ''|n|N|no|NO|:c|:b) ui_info "Cancelled."; return 1 ;;
            *) ui_error "Enter y or n." ;;
        esac
    done
}
invalid() { ui_error "Invalid choice. Select a listed option."; }

# Only simple literal deployment settings are read. Do not expand .env,
# invoke Compose with untrusted project files, or import arbitrary variables.
setting() {
    local key=$1 line value='' file=$directory/.env
    if [[ -v $key ]]; then printf '%s' "${!key}"; return; fi
    if [[ -e $file || -L $file ]]; then
        [[ -f $file && ! -L $file && -r $file ]] || return 1
        while IFS= read -r line || [[ -n $line ]]; do
            line=${line%$'\r'}
            [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?$key([[:space:]=:]|$) ]] || continue
            [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=[[:space:]]*(.*)$ ]] || return 1
            value=${BASH_REMATCH[2]}
            if [[ $value =~ ^\"([^\"]*)\"[[:space:]]*(#.*)?$ || $value =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
                value=${BASH_REMATCH[1]}
            else
                value=${value%%[[:space:]]#*}
                value=${value%"${value##*[![:space:]]}"}
                [[ $value != *[\"\']* ]] || return 1
            fi
            [[ $value != *['$'\\]* && $value != *[[:cntrl:]]* ]] || return 1
        done < "$file"
    fi
    printf '%s' "$value"
}

delegate() {
    local image
    local -a flags=(-i) args=()
    command -v docker >/dev/null || fail "Install the project's validator, jq, Mike Farah yq v4 and Supercronic, or use Docker." 3
    if docker compose version >/dev/null 2>&1; then ui_info "Compose available. You can also run docker compose run --rm configurator."; fi
    image=$(setting BACKUP_IMAGE) || fail "Export a literal BACKUP_IMAGE to resolve .env." 3
    image=${image:-ghcr.io/redakker/backupeverything:latest-legacy}
    [[ $image =~ ^[a-zA-Z0-9][a-zA-Z0-9._/@:-]*$ ]] || fail "Invalid BACKUP_IMAGE. Export a trusted image reference." 3
    [[ $directory != / && $directory != *,* && $directory != *\"* && $directory != *:* ]] ||
        fail "Use a dedicated Docker configuration directory without commas, colons or quotes." 3
    if ! docker image inspect "$image" >/dev/null 2>&1; then
        confirm "Cannot find $image locally. Pull this image?" || exit 3
        docker pull "$image" || fail "Check Docker daemon access and the configured image." 3
    fi
    [[ -t 0 && -t 1 ]] && flags+=(-t)
    [[ $color == no ]] && args+=(--no-color)
    ui_info "Starting the editor in $image."
    [[ ! -L $directory/data ]] || fail "The data directory must not be a symlink." 3
    exec docker run --rm "${flags[@]}" --no-healthcheck --log-driver none \
        --read-only --tmpfs /tmp --security-opt no-new-privileges --cap-drop ALL \
        --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER \
        -e "TERM=${TERM:-xterm}" -e NO_COLOR -e "BACKUP_HOST_ROOT=$tree" \
        --mount "type=bind,src=$directory,dst=/config" -v "$directory/data:/data" \
        --entrypoint /usr/local/bin/backup-config "$image" --config "/config/${file##*/}" "${args[@]}"
}

local_tools() {
    local tool
    for tool in jq yq supercronic flock findmnt sha256sum mktemp stat realpath cmp cp ln mv unlink; do
        command -v "$tool" >/dev/null || return 1
    done
    [[ $(yq --version 2>/dev/null) == *mikefarah/yq*'version v4.'* &&
       -r $LIB/config.jq && -r $LIB/config.sh && -r $LIB/filesystem.sh && -r $LIB/ssh.sh && -r $LIB/../backup.sh &&
       -f /usr/share/zoneinfo/UTC ]] || return 1
    yq -N -p=json -o=yaml -P '.' <<< '{"jobs":[]}' >/dev/null 2>&1 || return 1
    inspect draft <<< '{"jobs":[]}' 2>/dev/null | jq -e '.defaults.sync and .jobs==[]' >/dev/null
}

backend_setup() {
    local installed
    tree=$(setting BACKUP_HOST_ROOT) || tree='?'
    tree=${tree:-/}
    [[ $tree == /* && $tree != *[[:cntrl:]]* ]] || tree='?'
    if [[ $container == yes ]]; then
        LIB=/app/scripts/lib
        backend='Docker / modern'
        [[ ! -f /etc/rocky-release ]] || backend='Docker / legacy'
        local_tools || fail "Image lacks compatible tools. Update the selected backupeverything image." 3
        ui_info "Host filesystem checks are unavailable in this isolated configurator container."
        ui_info "Validation checks configuration structure and path relationships."
    else
        LIB=$home/scripts/lib
        if ! local_tools; then
            installed=$(type -P backup) && installed=$(realpath -e -- "$installed") && LIB=${installed%/*}/lib
            local_tools || delegate
        fi
        backend=Native
        if [[ ! -v HOST_ROOT && $tree != '?' ]]; then HOST_ROOT=${tree%/}; fi
        HOST_ROOT=${HOST_ROOT-}
    fi
    # shellcheck source=scripts/lib/config.sh
    source "$LIB/config.sh" || exit 3
    # shellcheck source=scripts/lib/filesystem.sh
    source "$LIB/filesystem.sh" || exit 3
    # shellcheck source=scripts/lib/ssh.sh
    source "$LIB/ssh.sh" || exit 3
    if [[ $tree == '?' ]]; then
        ui_info "Cannot resolve BACKUP_HOST_ROOT. Host filesystem hints are disabled."
    elif [[ $tree != / ]]; then
        ui_info "Compose maps /data to ${tree%/}/data. Native paths use HOST_ROOT."
    fi
}

# The inspect operations are for form hints only. Full validation always
# decodes the rendered candidate again through load_config.
inspect() { jq -ces --arg tz "${TZ:-}" --arg inspect "$1" -f "$LIB/config.jq"; }
cleanup_candidate() {
    if [[ -n $stage ]]; then
        rm -f -- "$stage/candidate" "$stage/previous"
        rmdir -- "$stage"
        stage=
    fi
}
cleanup() {
    cleanup_candidate
    if [[ -n $work ]]; then
        if [[ -d $work/.ssh ]]; then rmdir -- "$work/.ssh"; fi
        rm -f -- "$work"/{original,generated,removed,errors,check}
        rmdir -- "$work"
    fi
}
fingerprint() {
    local attr digest
    [[ ! -L $file && $(realpath -e -- "$directory") == "$directory" ]] || return 1
    if [[ ! -e $file ]]; then printf absent; return; fi
    [[ -f $file && -r $file ]] || return 1
    attr=$(stat -c '%d:%i:%h:%u:%g:%a:%y:%z' -- "$file") &&
        digest=$(sha256sum < "$file") && printf '%s %s' "$attr" "$digest"
}
check_original() {
    local now
    if ! now=$(fingerprint) || [[ $now != "$baseline" ]]; then
        ui_error "Configuration changed externally or became unsafe. Exit and reopen to reload before editing."
        return 1
    fi
}
diagnostics() {
    local line
    while IFS= read -r line; do
        case $line in
            *'yaml: line '*)
                if [[ $line =~ yaml:\ line\ ([0-9]+) ]]; then ui_error "Check YAML near line ${BASH_REMATCH[1]}."; fi
                continue ;;
            *'unknown field'*) line="${line%%: unknown field*}: unknown field" ;;
            *'duplicate YAML key:'*|*'invalid YAML'*|*'invalid cron expression'*|*'overlaps'*|*'timezone:'*|*'jq: error (at '*|CONFIG_INVALID:*) ;;
            *) continue ;;
        esac
        line=${line#*): }
        line=${line//"$work/original"/"$file"}
        ui_error "${line//[[:cntrl:]]/?}"
    done < "$work/errors"
}
validate_file() (
    # TZ and the runtime globals are scoped to this validation. Placement
    # protects the final config path, even when validating a temporary file.
    CONFIG_INPUT=$file
    configure_runtime && load_config "$1" && check_runtime_placement || exit 1
    printf '%s\n' "$CONFIG"
)
load_document() {
    baseline=$(fingerprint) || fail "Expected a readable regular file without symbolic links."
    if [[ $baseline == absent ]]; then
        original='{"jobs":[]}'
        validation='New draft'
        ui_info "New configuration. Choose 6 then a to create the first backup job."
    else
        cat -- "$file" > "$work/original" && check_original || exit 1
        if ! effective=$(validate_file "$work/original" 2>"$work/errors"); then
            diagnostics
            fail "Invalid configuration. Correct the YAML or restore a known good backup before reopening."
        fi
        yq -N -o=json -I=0 '[... | select(kind == "alias" or anchor != "" or
            (tag != "!!map" and tag != "!!seq" and tag != "!!str" and tag != "!!bool" and tag != "!!int" and tag != "!!float")) | path]' \
            -- "$work/original" | jq -e 'length==0' >/dev/null ||
            fail "Unsupported YAML tags, anchors or aliases. Expand them before editing."
        original=$(decode_config "$work/original") || exit 1
        validation=Valid
        ui_info "Loaded $file"
    fi
    draft=$original
}

same_document() {
    decode_config "$1" | jq -es --slurpfile expected <(printf '%s\n' "$draft") '. == $expected' >/dev/null
}
render() {
    regenerated=no
    yq -p=json -o=yaml -P '.' <<< "$draft" > "$work/generated" || return 1
    if [[ $baseline != absent ]]; then
        # Delete obsolete nodes before merging over the originals. Never
        # trust array merges or YAML styles to preserve the value types.
        jq -c --slurpfile next <(printf '%s\n' "$draft") '
            [paths as $p | select(try ($next[0]|getpath($p)==null) catch true) | $p]
            | sort_by(length) | reduce .[] as $p ([];
                if any(.[]; . as $q | $p[:($q|length)]==$q) then . else .+[$p] end)
            | sort | reverse' <<< "$original" > "$work/removed" || return 1
        if yq ea -N 'select(fi==2) as $drop | select(fi==1) as $new |
              select(fi==0) | delpaths($drop) | . *d $new' \
            -- "$work/original" "$work/generated" "$work/removed" > "$1" 2>/dev/null &&
            same_document "$1" 2>/dev/null; then return 0; fi
        regenerated=yes
    fi
    cat "$work/generated" > "$1" && same_document "$1"
}

validate_draft() {
    local target=${1:-$work/check}
    if ! render "$target"; then
        ui_error "Cannot encode draft safely. Check disk space and YAML value types."
        return 1
    fi
    if ! effective=$(validate_file "$target" 2>"$work/errors"); then
        validation=Failed
        diagnostics
        ui_error "Configuration validation failed. Fix the draft and retry."
        return 1
    fi
    validation=Valid
    if (( $# )); then
        ui_info "Draft validated. Nothing has been saved yet."
    else
        ui_success "Configuration validation passed."
    fi
    ui_info "Validation does not establish mount identity, data availability, capacity, SSH or MQTT connectivity."
    if [[ $container == no && $tree != '?' ]]; then
        local path role
        while IFS=$'\t' read -r role path; do
            path_hint "$path" "$role"
        done < <(jq -r '.paths[] | select(.path|startswith("/")) |
            [(if .write then "directory" else "path" end),.path] | join("\t")' <<< "$effective")
    fi
}


# All paths below are constructed from schema keys and bounded list indices,
# never from names or user-supplied jq expressions.
path_filter='($key | split(".") | map(tonumber? // .)) as $p | '
at() { jq -c --arg key "$1" "$path_filter"'getpath($p)' <<< "${2:-$draft}"; }
value() { jq -r --arg key "$1" "$path_filter"'getpath($p) | if .==null then "" else . end' <<< "$view"; }
refresh() {
    view=$(inspect draft <<< "$draft") || fail "Could not compute inherited settings." 3
}
change() {
    local next
    next=$(jq -ce "$@" <<< "$draft") || fail "Could not update the draft."
    if [[ $next != "$draft" ]]; then
        draft=$next
        validation=Outdated
        refresh
    fi
}
# Feed values over descriptors so long hooks never appear in process listings.
put() { change --arg key "$1" --slurpfile v <(printf '%s' "$2") "$path_filter"'setpath($p;$v[0])'; }
put_string() { change --arg key "$1" --rawfile v <(printf '%s' "$2") "$path_filter"'setpath($p;$v)'; }
unset_field() {
    [[ $(at "$1") != null ]] || return 0
    change --arg key "$1" "$path_filter"'delpaths([$p]) |
      reduce range(($p|length)-1;0;-1) as $n (.;
        if getpath($p[:$n]) == {} and ($p[$n-1]|type)=="string" then delpaths([$p[:$n]]) else . end)'
}

# A nested editor commits on Back and rolls back on Cancel. No mutations
# escape a cancelled job, even when a nested list was already accepted.
transaction() {
    local prior=$draft status_before=$validation
    if ! "$@"; then
        draft=$prior validation=$status_before
        refresh
        ui_info "Changes in this section discarded."
        return 1
    fi
    if [[ $draft == "$prior" ]] ||
        jq -e --slurpfile before <(printf '%s\n' "$prior") '.==$before[0]' <<< "$draft" >/dev/null; then
        draft=$prior
        validation=$status_before
        ui_info "Existing settings retained."
    else
        if [[ $draft != "$original" ]] && jq -e --slurpfile before <(printf '%s\n' "$original") \
                '.==$before[0]' <<< "$draft" >/dev/null; then
            draft=$original
        fi
        ui_success "Draft updated. Save from the main menu to apply changes."
    fi
}

show_values() {
    # Render a whole menu in one pass so large jobs remain responsive.
    local path label val source
    while IFS=$'\t' read -r path val source; do
        [[ -n $path ]] || continue
        case $path in
            *.min_free_space_mb) label='Free space reserve' ;;
            *.archive.enabled) label='Archive enabled' ;;
            *.sync.delete) label='Mirror deletion' ;;
            *.tls.enabled) label='TLS enabled' ;;
            *.sentinel.path) label='Sentinel path' ;;
            *.sentinel.value) label='Expected marker' ;;
            *.enabled) label='Enabled' ;;
            *) label=${path##*.}; label=${label//_/ } ;;
        esac
        [[ $path != *.min_free_space_mb || ! $val =~ ^[0-9]+$ ]] || val+=' MiB'
        printf '   %-18s %s%s%s %s[%s]%s\n' "$label" "$white" "$val" "$reset" "$dim" "$source" "$reset"
    done < <(jq -r --slurpfile raw <(printf '%s\n' "$draft") '
        . as $v | $ARGS.positional[] as $key |
        ($key|split(".")|map(tonumber? // .)) as $p |
        ($v|getpath($p)) as $val |
        [$key,
         (if $val==null then (if $p[-1]=="force" then "false" else "unset" end)
          elif ($val|type)=="array" then "\($val|length) entries"
          elif $p[-1]=="command" or $p[-1]=="value" then "<hidden>"
          else $val|tostring end),
         (if (try ($raw[0]|getpath($p)) catch null)!=null then
            if $p[0]=="jobs" then "job override" elif $p[0]=="defaults" then "global default" else "configured" end
          elif $p[0]=="jobs" and ($p[3]|type)!="number" and
               ($raw[0]|getpath(["defaults"]+$p[2:]))!=null then "global default"
          else "built-in default" end)] | @tsv' --args "$@" <<< "$view")
}

has_changes() { [[ $draft != "$original" || ${#removed_ssh[@]} -gt 0 ]]; }

changes() {
    local mark path description shade
    ui_section "CONFIGURATION CHANGES"
    if ! has_changes; then ui_info "No changes."; return; fi
    for path in "${removed_ssh[@]}"; do ui_warning "Saving removes the local SSH files for '$path'."; done
    while IFS=$'\t' read -r mark path description; do
        case $mark in +) shade=$green ;; -) shade=$red ;; *) shade=$orange ;; esac
        printf ' %s%s %s%s  %s\n' "$shade" "$mark" "$path" "$reset" "$description"
    done < <(jq -r --slurpfile before <(printf '%s\n' "$original") '
      def report($a;$b;$p):
        if $a==$b then empty
        elif (($a|type)=="object" and ($b|type)=="object") or
             (($p|length)!=2 or $p[0]!="jobs") and
             (($a==null and ($b|type)=="object") or ($b==null and ($a|type)=="object")) then
          ((($a//{})|keys)+(($b//{})|keys)|unique[]) as $k | report($a[$k];$b[$k];$p+[$k])
        elif $p==["jobs"] then
          ([$a[].name]+[$b[].name]|unique[]) as $n |
          report(first($a[]|select(.name==$n))//null;first($b[]|select(.name==$n))//null;["jobs",$n])
        elif ($a|type)=="array" and ($b|type)=="array" then
          range(0; [($a|length),($b|length)]|max) as $i | report($a[$i];$b[$i];$p+[$i])
        else
          [(if $a==null then "+" elif $b==null then "-" else "~" end),
           ($p|map(tostring)|join(".")),
           (if any($p[]; .=="pre_commands" or .=="post_commands" or .=="sentinel" or .=="mqtt")
             then "<hidden>"
            elif $p[0]=="jobs" and ($p|length)==2 then
              (if $a==null then "New backup job" else "Removed backup job" end)
            elif (($a|type)=="object" or ($b|type)=="object") then "entry"
            else "\($a|tojson) -> \($b|tojson)" end)] | @tsv
        end;
        report($before[0];.;[]),
        (if ([$before[0].jobs[].name] as $a | [.jobs[].name] as $b |
              ($a|sort)==($b|sort) and $a!=$b) then "~\tjobs\torder changed" else empty end)' <<< "$draft")
}

safety_summary() {
    local names
    names=$(jq -r '[.jobs[] | select(.sync.delete) | .name] | join(", ")' <<< "$effective")
    [[ -z $names ]] || ui_warning "Mirror deletion for $names also applies to plain SSH copies. Dry runs skip remote checks."
    if jq -e '.mqtt.enabled and (.mqtt.tls.enabled|not)' <<< "$effective" >/dev/null; then
        ui_warning "Plaintext MQTT can expose credentials and reports."
    fi
    if jq -e '.jobs[] | .. | objects | select(.required_mount and (.sentinel|not))' <<< "$effective" >/dev/null; then
        ui_warning "Docker will reject a required mount without a matching sentinel at run time."
    fi
    if [[ $(at defaults) != "$(at defaults "$original")" ]]; then
        names=$(jq -r --slurpfile old <(printf '%s\n' "$original") '
          . as $d | [.jobs[] | . as $j |
          select(any($old[0].jobs[]; .name==$j.name)) |
          select((($old[0].defaults // {}) * $j) != (($d.defaults // {}) * $j)) | .name] | join(", ")' <<< "$draft")
        [[ -z $names ]] || ui_warning "Changed defaults affect jobs including $names. Review inherited settings."
    fi
    if [[ $regenerated == yes ]]; then ui_warning "Full YAML regeneration required. Comments and formatting may be lost."
    elif [[ $baseline != absent ]]; then ui_info "Formatting and comment placement may change. The backup retains the original bytes."; fi
}

# A directory descriptor is shared by bind mounts even as config.yaml
# changes inode. No lock file or stale PID needs to be managed.
commit_file() {
    local candidate=$stage/candidate previous=$stage/previous stamp suffix='' i=0 owner mode saved
    flock -n 9 || { save_error="Cannot lock the configuration directory. Another editor may be saving."; return 1; }
    check_original || return 1
    backup_path=
    if [[ $baseline != absent ]]; then
        owner=$(stat -c '%u:%g' -- "$file") && mode=$(stat -c '%a' -- "$file") || return 1
        [[ $(stat -c %h -- "$file") == 1 && -w $file && $mode =~ ^[0-7]{1,3}$ ]] ||
            { save_error="Use a writable regular configuration without hard links or special mode bits."; return 1; }
        cp --attributes-only --preserve=mode,ownership -- "$file" "$candidate" &&
            cp --preserve=mode,ownership -- "$file" "$previous" &&
            cmp -s -- "$file" "$previous" || return 1
        [[ $(stat -c '%u:%g:%a' -- "$previous") == "$owner:$mode" ]] || return 1
        stamp=$(date +%Y%m%d-%H%M%S) || return 1
        while [[ -e $file.bak.$stamp$suffix || -L $file.bak.$stamp$suffix ]]; do
            ((++i))
            suffix=.$i
        done
        backup_path=$file.bak.$stamp$suffix
        ln -T -- "$previous" "$backup_path" ||
            { save_error="Could not create the configuration backup."; return 1; }
    else
        mode=600
        owner=$(stat -c '%u:%g' -- "$candidate") || return 1
        if [[ $EUID == 0 && $container == yes ]]; then
            owner=$(stat -c '%u:%g' -- "$directory") && chown -- "$owner" "$candidate" || return 1
        fi
    fi
    [[ -f $candidate && ! -L $candidate && $(stat -c '%u:%g:%a' -- "$candidate") == "$owner:$mode" &&
       $(sha256sum < "$candidate") == "$validated_hash" ]] || return 1
    check_original || return 1
    if [[ $baseline == absent ]]; then
        # Link without replacement closes the create-if-absent race.
        ln -T -- "$candidate" "$file" && unlink "$candidate" || return 1
    else
        mv -fT -- "$candidate" "$file" || return 1
    fi
    if ! saved=$(fingerprint) || [[ $(sha256sum < "$file") != "$validated_hash" ]] ||
        ! cat -- "$file" > "$work/original" || [[ $(fingerprint) != "$saved" ]]; then
        fail "Replacement completed but verification failed. Inspect $file and ${backup_path:-the new file} before using it."
    fi
    baseline=$saved original=$draft
    remove_saved_ssh_files
}

apply_help() {
    ui_success "Configuration saved to $file"
    [[ -z $backup_path ]] || ui_info "Previous configuration saved to $backup_path"
    [[ $container == no ]] || ui_info "These are container paths in the mounted host directory."
    ui_info "The backup service was left unchanged."
    ui_warning "Recreation can run enabled run_on_startup jobs."
    ui_info "On the host, recreate the service to pick up the replacement file bind."
    printf '  docker compose up -d --force-recreate backup\n  docker compose ps backup\n  docker compose logs --tail=80 backup\n'
    [[ $container == yes ]] || ui_info "Native installations use the file on the next CLI run. Restart a native scheduler through its supervisor."
}
save_attempt() {
    local validated_hash backup_path
    verify_private_stage || return 1
    validate_draft "$stage/candidate" || { save_error="Check the draft and the validation messages above."; return 1; }
    validated_hash=$(sha256sum < "$stage/candidate") || return 1
    changes
    safety_summary
    confirm "Save this configuration to $file?" || { save_error=; return 1; }
    commit_file 9<"$directory" || return 1
    save_error=
    apply_help
}

# Some Windows-backed mounts ignore the creation mode even with umask 077.
# Verify empty staging objects before writing any configuration content.
verify_private_stage() {
    local mode
    mode=$(stat -c %a -- "$stage") || return 1
    # A setgid parent can propagate its group bit to the private directory.
    if [[ $mode != 700 && $mode != 2700 ]]; then
        save_error="Temporary directory mode is 0$mode. Private access (0700) is required."
        return 1
    fi
    (set -C; : > "$stage/candidate") || return 1
    mode=$(stat -c %a -- "$stage/candidate") || return 1
    if [[ $mode != 600 ]]; then
        save_error="Temporary file mode is 0$mode. Private access (0600) is required."
        return 1
    fi
}

save() {
    local result
    if [[ $baseline != absent ]] && ! has_changes; then ui_info "Configuration unchanged."; return; fi
    save_error="Check directory access, file ownership, permissions and filesystem support."
    if [[ $container == yes ]]; then
        local mount
        mount=$(findmnt -rn -T "$directory" -o TARGET) || mount=
        case $mount in
            ''|/|/tmp|/dev|/dev/*|/sys|/sys/*|/proc|/proc/*)
                save_error="Mount the host configuration directory before saving."
                return 1 ;;
        esac
    fi
    check_original || return 1
    stage=$(mktemp -d -- "$directory/.backup-config.XXXXXXXX") ||
        { save_error="Cannot create a private candidate. Check directory permissions or --user."; return 1; }
    save_attempt
    result=$?
    cleanup_candidate
    return "$result"
}


# Form controls. Exit status 1 cancels, 2 goes back one wizard step.
number_ok() { [[ $1 =~ ^[0-9]{1,10}$ ]] && (( 10#$1 >= $2 && 10#$1 <= $3 )); }
ask_number() {
    while :; do
        prompt "$1 ($2-$3)"
        case $answer in :b) return 2 ;; :c) return 1 ;; esac
        if number_ok "$answer" "$2" "$3"; then answer=$((10#$answer)); return 0; fi
        ui_error "Enter an integer from $2 to $3."
    done
}
path_hint() {
    local mapped
    [[ $container == no && $tree != '?' ]] || return 0
    mapped=$(host_path "$1")
    if ! path_without_links "$mapped"; then ui_warning "Symbolic link in path $mapped."
    elif [[ ! -e $mapped ]]; then ui_warning "$mapped does not currently exist. The editor will not create it."
    elif [[ $2 == directory && ( ! -d $mapped || ! -w $mapped || ! -x $mapped ) ]]; then
        ui_warning "$mapped must be a writable directory at run time."
    elif [[ $2 == mount ]] && ! findmnt -rn --mountpoint "$mapped" >/dev/null; then
        ui_warning "$mapped is not currently a local mount point."
    elif [[ ! -r $mapped ]]; then ui_warning "Cannot read $mapped."
    fi
}
read_multiline() {
    local block='' join=
    ui_info "Finish with :end on a line by itself. Use ::end for literal :end, :c to cancel."
    ui_info "Include a blank last line to keep a final newline."
    while :; do
        prompt '>'
        case $answer in
            :end) answer=$block; return 0 ;;
            :c) return 1 ;;
            ::*) answer=${answer#:} ;;
        esac
        block+=$join$answer
        join=$'\n'
    done
}

# answer is data, never shell syntax. Even command text goes through --arg.
field() {
    local key=$1 label=$2 kind=$3 required=${4:-no} min max old system_zone='' note=
    old=$(at "$key")
    case $kind in
        bool) note=' (y/n)' ;;
        number:*) min=${kind#*:}; max=${min#*:}; min=${min%:*}; note=" ($min-$max)" ;;
        level) note=' (1 Debug, 2 Info, 3 Warn, 4 Error)' ;;
        format) note=' (1 tar.gz)' ;;
        timezone)
            ui_info "Schedules, logs, timestamps and MQTT reports share this zone."
            option 1 'UTC'; option 2 'Europe/Budapest'; option 3 'Custom IANA zone'
            if [[ $container == no ]]; then
                system_zone=$(realpath -e /etc/localtime 2>/dev/null) || system_zone=
                system_zone=${system_zone#/usr/share/zoneinfo/}
                if valid_timezone "$system_zone"; then option 4 "System ($system_zone)"; else system_zone=; fi
            else ui_info "The container timezone may differ from the host."; fi ;;
        command) note=' (:m for multiline input)' ;;
        location) note=' (1 source, 2 destination, :u local runtime)' ;;
    esac
    if [[ $old != null && $kind != command && $kind != marker ]]; then
        printf '%s Current %s%s\n' "$dim" "$old" "$reset"
    fi
    while :; do
        prompt "$label$note >"
        case $answer in
            :b) ui_info "Back. Value retained."; return 2 ;;
            :c) ui_info "Edit cancelled."; return 1 ;;
            '')
                if [[ $required == yes && $old == null ]]; then ui_error "$label is required."; continue; fi
                ui_info "Existing value retained."; return 0 ;;
            :i|:u)
                if [[ $required == yes ]]; then ui_error "Cannot unset $label."; continue; fi
                if [[ $key == *.sync.delete && $old == false && $(value defaults.sync.delete) == true ]]; then
                    confirm_delete || return 1
                fi
                unset_field "$key"
                ui_info "$label now uses the inherited or built-in setting."; return 0 ;;
            ::*) answer=${answer#:} ;;
            :m) if [[ $kind == command ]]; then read_multiline || return 1; fi ;;
        esac
        if [[ $kind != command && $answer == *[[:cntrl:]]* || -z $answer ]]; then
            ui_error "Enter a nonempty value without control characters."; continue
        fi
        case $kind in
            bool)
                case $answer in
                    y|Y|yes|true|1) answer=true ;;
                    n|N|no|false|0) answer=false ;;
                    *) ui_error "Enter y or n."; continue ;;
                esac
                if [[ $key == *.sync.delete && $answer == true ]]; then confirm_delete || return 1; fi
                put "$key" "$answer" ;;
            number:*)
                number_ok "$answer" "$min" "$max" || { ui_error "Enter an integer from $min to $max."; continue; }
                put "$key" "$((10#$answer))" ;;
            *)
                case $kind in
                    identifier|job)
                        [[ $answer =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}$ ]] ||
                            { ui_error "Use 1-63 ASCII letters, digits, _ or -, starting with a letter or digit."; continue; }
                        if [[ $kind == job ]] && jq -e --arg n "$answer" --arg k "$key" '
                            .jobs|to_entries|any(.value.name==$n and "jobs.\(.key).name"!=$k)' <<< "$draft" >/dev/null; then
                            ui_error "Job name already exists."; continue
                        fi ;;
                    env) [[ $answer =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { ui_error "Enter an environment variable name."; continue; } ;;
                    host) [[ $answer =~ ^[A-Za-z0-9_:][A-Za-z0-9_.:-]*$ ]] || { ui_error "Invalid broker host."; continue; } ;;
                    topic) [[ $answer != *[+#]* && $answer != */ ]] || { ui_error "No wildcards or trailing slash."; continue; } ;;
                    location)
                        case $answer in
                            1|source) answer=source ;;
                            2|destination) answer=destination ;;
                            *) invalid; continue ;;
                        esac ;;
                    directory|path|mount|secret|source_directory)
                        if [[ $answer != /* || /$answer/ == */./* || /$answer/ == */../* ||
                            ( $kind != mount && -z ${answer//\//} ) ]]; then
                            ui_error "Use an absolute path without . or .. segments. Data paths cannot be /."; continue
                        fi
                        [[ $kind == secret || $kind == source_directory ]] || path_hint "$answer" "$kind" ;;
                    remote|remote_path)
                        if [[ $(at "${key%.destination}.connection") != null ]]; then
                            [[ $answer == /* ]] || { ui_error 'Use an absolute remote path.'; continue; }
                        else
                            [[ $answer != /* ]] || { ui_error "Use user@host:/absolute/path."; continue; }
                        fi ;;
                    level)
                        case ${answer,,} in
                            1|debug) answer=debug ;; 2|info) answer=info ;; 3|warn) answer=warn ;; 4|error) answer=error ;;
                            *) invalid; continue ;;
                        esac ;;
                    format) [[ $answer == 1 || $answer == tar.gz ]] || { invalid; continue; }; answer=tar.gz ;;
                    timezone)
                        case $answer in
                            1) answer=UTC ;; 2) answer=Europe/Budapest ;; 3) prompt "IANA timezone >"; case $answer in :c|:b) return 1 ;; esac ;;
                            4) answer=$system_zone ;;
                        esac
                        valid_timezone "$answer" || { ui_error "Unknown IANA timezone."; continue; } ;;
                esac
                put_string "$key" "$answer" ;;
        esac
        if [[ $old == "$(at "$key")" ]]; then ui_info "Existing value retained."
        else ui_success "$label updated in the draft."; fi
        return 0
    done
}
confirm_delete() {
    ui_warning "Files removed from a source may also be deleted from its mirror subtree."
    ui_warning "Review --dry-run before running this job."
    confirm "Enable mirror deletion?"
}

# A descriptor holds the relative key, label, control and optional help.
# Shared forms use the same controls for global defaults and job overrides.
form() {
    local heading=$1 prefix=$2 row key label kind hint n required
    shift 2
    local -a rows=("$@") keys=()
    for row; do keys+=("${prefix:+$prefix.}${row%%|*}"); done
    while :; do
        ui_section "$heading"
        show_values "${keys[@]}"
        n=0
        for row; do
            IFS='|' read -r key label kind hint <<< "$row"
            option "$((++n))" "$label"
        done
        option 0 'Back'
        prompt 'Select (:c cancels section) >'
        case $answer in
            :b|0) return 0 ;; :c) return 1 ;;
        esac
        number_ok "$answer" 1 "$n" || { invalid; continue; }
        n=$((10#$answer-1))
        IFS='|' read -r key label kind hint <<< "${rows[n]}"
        [[ -z $hint ]] || ui_info "$hint"
        key=${keys[n]}
        case $kind in
            protection) transaction mount_editor "$prefix" ;;
            auth) transaction authentication ;;
            connection) transaction choose_copy_connection "$prefix" ;;
            enable_mqtt) transaction enable_mqtt ;;
            *) required=no
               [[ $kind == *! ]] && required=yes
               field "$key" "$label" "${kind%!}" "$required" ;;
        esac
    done
}

schedule_text() {
    local cron=$1 minute hour day month week rest
    local -a days=(Sunday Monday Tuesday Wednesday Thursday Friday Saturday)
    read -r minute hour day month week rest <<< "$cron"
    if [[ $month == '*' && -z $rest ]]; then
        if [[ $hour == '*' && $day == '*' && $week == '*' ]]; then
            case $minute in
                '*') printf 'Every minute'; return ;;
                '*/5'|'*/15'|'*/30') printf 'Every %s minutes' "${minute#*/}"; return ;;
            esac
            if [[ $minute =~ ^[0-9]{1,2}$ ]]; then printf 'Hourly at :%02d' "$((10#$minute))"; return; fi
        elif [[ $minute =~ ^[0-9]{1,2}$ && $hour =~ ^[0-9]{1,2}$ ]]; then
            if [[ $day == '*' && $week == '*' ]]; then printf 'Daily'
            elif [[ $day == '*' && $week =~ ^[0-6]$ ]]; then printf '%s' "${days[week]}"
            elif [[ $day =~ ^[0-9]{1,2}$ && $week == '*' ]]; then printf 'Monthly on day %s' "$day"
            else printf 'Custom cron'; return; fi
            printf ' at %02d:%02d' "$((10#$hour))" "$((10#$minute))"; return
        elif [[ $minute =~ ^[0-9]{1,2}$ && $hour =~ ^\*/[0-9]+$ && $day == '*' && $week == '*' ]]; then
            printf 'Every %s hours from midnight at :%02d' "${hour#*/}" "$((10#$minute))"; return
        fi
    fi
    printf 'Custom cron'
}
schedule_editor() {
    local key=$1 cron minute hour day week kind current normalized rc
    current=$(value "$key")
    while :; do
        ui_section "Schedule / $(value timezone)"
        [[ -z $current ]] || ui_info "$(schedule_text "$current")  ($current)"
        option 1 'Every minute'; option 2 'Every 5 minutes'; option 3 'Every 15 minutes'
        option 4 'Every 30 minutes'; option 5 'Every hour'; option 6 'Every N hours'
        option 7 'Daily'; option 8 'Weekly'; option 9 'Monthly'; option 10 'Custom cron'
        prompt "Schedule type >"
        kind=$answer day='*' week='*' hour='*'
        case $kind in
            :b) return 2 ;; :c) return 1 ;;
            '') if [[ -n $current ]]; then ui_info "Schedule retained."; return 0; fi; invalid; continue ;;
            1) minute='*' ;; 2) minute='*/5' ;; 3) minute='*/15' ;; 4) minute='*/30' ;;
            5|6)
                if [[ $kind == 6 ]]; then
                    ui_info "Hour steps restart at midnight. The last gap can be shorter."
                    ask_number "Hour step" 1 23 || return $?
                    hour="*/$answer"
                fi
                ask_number "Minute" 0 59 || return $?
                minute=$answer ;;
            7|8|9)
                if [[ $kind == 8 ]]; then
                    ask_number "Day (0 Sunday, 1 Monday ... 6 Saturday)" 0 6 || return $?
                    week=$answer
                elif [[ $kind == 9 ]]; then
                    ui_info "Shorter months without this date are skipped."
                    ask_number "Day of month" 1 31 || return $?
                    day=$answer
                fi
                prompt "Time (HH:MM) >"
                case $answer in :c) return 1 ;; :b) continue ;; esac
                [[ $answer =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]] ||
                    { ui_error "Use a 24-hour time such as 03:00."; continue; }
                hour=$((10#${BASH_REMATCH[1]})) minute=$((10#${BASH_REMATCH[2]})) ;;
            10) prompt "Five cron fields >"; case $answer in :c) return 1 ;; :b) continue ;; esac ;;
            *) invalid; continue ;;
        esac
        if [[ $kind == 10 ]]; then cron=$answer; else cron="$minute $hour $day * $week"; fi
        normalized=$(jq -n --arg s "$cron" '$s' | inspect schedule 2>/dev/null | jq -er .)
        rc=$?
        if (( rc )) || ! valid_schedule "$normalized"; then ui_error "Invalid cron expression."; continue; fi
        put_string "$key" "$normalized"
        ui_success "Schedule configured in draft. $(schedule_text "$normalized") ($normalized)"
        return 0
    done
}


general() {
    form "General settings" '' 'name|Project name|identifier' 'timezone|Timezone|timezone'
}
scheduler() {
    ui_info "Independent jobs normally wait for each other. Startup and --all stay sequential."
    ui_warning "Parallel execution can increase disk, CPU and network load."
    form "Scheduler settings" scheduler 'parallel_jobs|Allow parallel jobs|bool'
}
logging() {
    ui_info "Unset directory (:u) uses the state volume. Zero days disables automatic cleanup."
    form "Logging settings" logging 'directory|Existing log directory|directory' \
        'retention_days|Retention days|number:0:36500' 'level|Log level|level'
}
enable_mqtt() {
    field mqtt.enabled 'Enable MQTT' bool || return 1
    if [[ $(value mqtt.enabled) == true && ! $(value mqtt.host) ]]; then
        field mqtt.host "Broker host" host yes || return 1
    fi
}
credential() {
    local which=$1 mode=$2 other=file
    if [[ $mode == advanced ]]; then
        prompt "$which source (1 none, 2 environment, 3 secret file, Enter keeps) >"
        case $answer in
            1) unset_field "mqtt.${which}_file"; unset_field "mqtt.${which}_env"; return ;;
            2) mode='env' ;; 3) mode='file' ;; '') return 0 ;; *) return 1 ;;
        esac
    fi
    if [[ $mode == env ]]; then
        field "mqtt.${which}_env" "$which variable NAME" env || return 1
    else
        other='env'
        field "mqtt.${which}_file" "$which secret file path" secret || return 1
    fi
    if [[ -n $(value "mqtt.${which}_$mode") ]]; then unset_field "mqtt.${which}_$other"; fi
}
section_valid() {
    if ! at "$2" | inspect "$1" > /dev/null 2>"$work/errors"; then
        diagnostics
        return 1
    fi
}
authentication() {
    local mode
    ui_info "Configure the named variables or private files separately in the backup service."
    ui_warning "Never enter a password here. Enter keeps existing references. :u removes one."
    while :; do
        ui_section 'MQTT / Authentication'
        show_values mqtt.username_env mqtt.username_file mqtt.password_env mqtt.password_file
        option 1 'No authentication (remove all references)'
        option 2 'Environment variables'; option 3 'Secret files'; option 4 'Advanced per credential'
        option 0 'Back'
        prompt 'Authentication >'
        case $answer in
            :c) return 1 ;; 0|:b) return 0 ;;
            1) change 'del(.mqtt.username_file,.mqtt.password_file,.mqtt.username_env,.mqtt.password_env)'
               ui_success "Authentication references removed from draft."; continue ;;
            2) mode='env' ;; 3) mode='file' ;; 4) mode=advanced ;;
            *) invalid; continue ;;
        esac
        credential username "$mode" && credential password "$mode" || return 1
        if jq -e '.mqtt | (.password_env or .password_file) and (.username_env or .username_file | not)' <<< "$draft" >/dev/null; then
            ui_error "A password requires a username. Select a username or cancel."
        fi
    done
}
mqtt_editor() {
    ui_warning "Without TLS, reports and credentials travel in plaintext. No connection is made here."
    ui_info "Unset the port for automatic selection. Disabling MQTT keeps broker settings."
    while :; do
        form 'MQTT settings' mqtt 'enabled|Enable MQTT|enable_mqtt' 'host|Broker host|host' \
            'port|Port|number:1:65535|Automatic port is 1883 or 8883 with TLS. Port 8883 requires TLS.' \
            'topic|Topic prefix|topic' 'retain|Retain reports|bool' 'qos|QoS|number:0:2' \
            'timeout_seconds|Timeout in seconds|number:1:60' 'attempts|Attempts|number:1:5' \
            'tls.enabled|TLS|bool|Remove any custom CA and explicit port 8883 before disabling TLS.' \
            'tls.ca_file|Custom CA file|secret|Requires TLS. Unset for system certificates.' \
            'username_env|Authentication|auth' \
            'monitoring.enabled|Read-only monitoring|bool|Requires MQTT and a unique instance ID.' \
            'monitoring.instance_id|Stable instance ID|identifier' \
            'monitoring.heartbeat_interval|Heartbeat in seconds|number:10:3600' \
            'homeassistant.enabled|Home Assistant Discovery|bool|Requires monitoring.' \
            'homeassistant.discovery_prefix|Discovery prefix|identifier' || return 1
        [[ $(at mqtt) == null ]] && return 0
        section_valid mqtt mqtt && return 0
        ui_error "Resolve the MQTT settings or cancel with :c."
    done
}

sync_editor() {
    form 'Synchronization' "$1.sync" \
        'delete|Delete removed files|bool|Deletion applies only within each source directory subtree.' \
        'min_free_space_mb|Free space reserve (MiB)|number:0:1000000000|Minimum free space before each operation.' \
        'hardlinks|Preserve hardlinks|bool|Preserve links within each directory transfer.' \
        'acls|Preserve ACLs|bool|Copy access rules for named users and groups.' \
        'xattrs|Preserve extended attributes|bool|Copy filesystem metadata such as user.comment.'
}
force_control='force|Allow creation|bool|The job may create this missing destination under a writable bind. The editor creates nothing.'
retention_control='retention_count|Retention count|number:0:100000|Count completed archives. Zero keeps all.'
reserve_control='min_free_space_mb|Free space reserve (MiB)|number:0:1000000000|Omit to use the job sync reserve.'
mount_control='required_mount|Mount and sentinel|protection'
archive_editor() {
    ui_info 'The mirror tracks current files. Compressed archives preserve earlier versions.'
    ui_info 'With SSH copies, enable archiving and specify a directory to keep local archives too.'
    ui_info 'Without SSH copies the default is <destination>.archives/<job-name>. Zero keeps all completed archives.'
    form 'Archive settings' "$1.archive" 'enabled|Create archives|bool' 'directory|Directory|directory' \
        'format|Archive format|format' "$force_control" "$retention_control" "$reserve_control" "$mount_control" || return 1
    if [[ $(value "$1.archive.enabled") == false ]] &&
        at "$1.copies" "$view" | jq -e 'any(.[]?; .connection==null and (.destination | startswith("/")))' >/dev/null; then
        ui_warning 'Local copies require archiving. Enable it or remove local copies before saving.'
    fi
}
edit_sentinel() {
    local prefix=$1
    # A sentinel is an atomic pair in the input schema, even under defaults.
    field "$prefix.sentinel.path" "Sentinel file" path yes &&
        field "$prefix.sentinel.value" "Expected value" marker yes
}
mount_editor() {
    local prefix=$1
    ui_warning "A disconnected drive can leave a directory on the system disk. Writes could go to the wrong filesystem."
    ui_info "Native runs can verify an exact mount alone. Docker requires a matching sentinel on that visible mount."
    ui_info "Host inspection cannot prove what a running container sees. Create the marker separately."
    while :; do
        ui_section "Mount protection / $prefix"
        show_values "$prefix.required_mount" "$prefix.sentinel.path" "$prefix.sentinel.value"
        option 1 'Required mount'; option 2 'Sentinel path and expected value'
        option 3 'Remove sentinel override'; option 0 'Back'
        prompt "Select >"
        case $answer in
            1) field "$prefix.required_mount" "Required mount" mount ;;
            2) transaction edit_sentinel "$prefix" ;;
            3) unset_field "$prefix.sentinel"; ui_info "Using inherited sentinel setting." ;;
            0|:b) return 0 ;; :c) return 1 ;; *) invalid ;;
        esac
    done
}

# List items remain in their short form until the first structured change.
# Materialize the raw inherited list, never a runtime-normalized version.
materialize() {
    local raw=null
    if [[ $(at "$1") == null ]]; then
        if [[ $1 == jobs.* ]]; then raw=$(at "defaults.${1##*.}"); fi
        if [[ $raw == null ]]; then raw='[]'; fi
        put "$1" "$raw"
    fi
}
short_item() {
    local key=$1 member=$2 compact=no item
    item=$(at "$key")
    if [[ $item == null || $item == \"* ]]; then
        compact=yes
        if [[ $item == null ]]; then
            field "$key" "$member" "$member" yes || return 1
            if [[ $member == path ]]; then return 0; fi
        fi
        change --arg key "$key" --arg m "$member" "$path_filter"'setpath($p;{($m):getpath($p)})'
    fi
    if [[ $member == path ]]; then
        form 'Source details' "$key" 'path|Source file or directory|path!' "$mount_control" || return 1
    else
        form 'Hook details' "$key" 'command|Command text|command!' \
            'timeout_seconds|Timeout in seconds|number:1:86400|Default 300 seconds.' \
            'continue_on_error|Continue after an error|bool|Default false. A failed post-command still fails the job.' \
            'run_on|Execution location|location|Omit for local execution. Pull source and push destination run over SSH.' || return 1
    fi
    if [[ $compact == yes && $(at "$key" | jq length) == 1 ]]; then put "$key" "$(at "$key.$member")"; fi
}
ssh_storage() {
    configure_runtime || return 1
    if [[ $container == yes && $(findmnt -rn -T "$DATA_DIR" -o TARGET) != "$DATA_DIR" ]]; then
        ui_error "Mount the persistent data directory at $DATA_DIR before managing SSH connections."
        return 1
    fi
}

ssh_list() {
    ui_section 'Configured SSH connections'
    printf '%-20s %-32s %-6s %s\n' NAME HOST PORT USERNAME
    local name host port user
    while IFS=$'\t' read -r name host port user; do
        printf '%-20s %-32s %-6s %s\n' "$name" "$host" "$port" "$user"
    done < <(jq -r '.ssh_connections//{} | to_entries[] | [.key,.value.host,(.value.port//22),.value.username]|@tsv' <<< "$draft")
}

ssh_select() {
    local mode=${1:-existing} name label count=0
    local -a names=()
    ui_section 'Select SSH connection'
    while IFS=$'\t' read -r name label; do
        names+=("$name")
        option "$((++count))" "$name ($label)"
    done < <(jq -r '.ssh_connections//{} | to_entries[] |
        [.key, "\(.value.username)@\(.value.host):\(.value.port//22)"] | @tsv' <<< "$draft")
    if [[ $mode == copy || $mode == source ]]; then
        option "$((count+1))" 'Create new SSH connection'
        if [[ $mode == source ]]; then
            option "$((count+2))" 'Define new SSH connection offline (set up keys later)'
        else
            ui_info 'For legacy SSH, enter user@host:/absolute/path directly.'
        fi
    elif (( !count )); then ui_info 'No SSH connections configured.'; return 1; fi
    option 0 Back
    prompt 'Select >'
    case $answer in 0|:b|:c) return 1 ;; esac
    if number_ok "$answer" 1 "$count"; then selected_ssh=${names[10#$answer-1]}
    elif [[ $mode != existing && $answer == "$((count+1))" ]]; then ssh_add
    elif [[ $mode == source && $answer == "$((count+2))" ]]; then ssh_add offline
    elif [[ $mode == copy && $answer == *@*:/* ]]; then selected_ssh=
    else invalid; return 1; fi
}

# Link a freshly generated pair into place without replacing an existing key.
ssh_generate() (
    local tmp
    tmp=$(mktemp -d -- "$SSH_DIR/.new.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp/key" "$tmp/key.pub"; rmdir -- "$tmp"' EXIT
    ssh-keygen -q -t ed25519 -N '' -C "backupeverything-$1" -f "$tmp/key" </dev/null &&
        [[ $(stat -c %a -- "$tmp/key") == 600 ]] &&
        ln -T -- "$tmp/key" "$SSH_KEY" && ln -T -- "$tmp/key.pub" "$SSH_KEY.pub"
)

ssh_key_pair() {
    if [[ ! -e $SSH_KEY ]]; then
        [[ ! -e $SSH_KEY.pub ]] || return 1
        ssh_generate "$1" || return 1
    fi
    # Recover an interrupted install without ever replacing the private key.
    local public
    public=$(ssh-keygen -y -P '' -f "$SSH_KEY") || return 1
    [[ $public == 'ssh-ed25519 '* ]] || return 1
    if [[ ! -e $SSH_KEY.pub ]]; then
        (set -C; printf '%s\n' "$public" > "$SSH_KEY.pub") || return 1
    fi
    # ssh-copy-id would install every line in this file.
    awk -v key="$public" 'BEGIN {split(key,k)} NR!=1 || $1!=k[1] || $2!=k[2] {bad=1}
        END {exit (bad || NR!=1)}' "$SSH_KEY.pub"
}

ssh_scan_failure() {
    local endpoint=$1:$2 reason
    [[ $1 != *:* ]] || endpoint="[$1]:$2"
    # Only show known diagnostics. Scanner output can include untrusted server banners.
    case $(< "$work/errors") in
        *'Connection refused'*) reason='Connection refused. Check the SSH port and server.' ;;
        *'Network is unreachable'*|*'No route to host'*) reason='Network is unreachable. Check routing to the server.' ;;
        *'timed out'*|*'Timeout'*) reason='Connection timed out. Check the port and firewall.' ;;
        *'getaddrinfo'*|*'Could not resolve'*) reason='Cannot resolve the hostname. Check the name and DNS.' ;;
        *'Operation not permitted'*|*'Permission denied'*) reason='Connection blocked. Check network permissions.' ;;
        *'no matching'*) reason='SSH negotiation failed. Check the SSH algorithms supported by both sides.' ;;
        *) reason='No supported host key received. Check SSH access to this address and port.' ;;
    esac
    ui_error "Cannot obtain an SSH host key for $endpoint. $reason"
    if [[ $container == yes ]] && awk 'NR > 2 && $1 != "lo:" {exit 1}' /proc/net/dev 2>/dev/null; then
        ui_info 'The configurator has only loopback networking. Remove network_mode: none or --network none and restart the editor.'
    fi
}

ssh_trust_host() {
    local host=$1 port=$2 label=$1 key fingerprint
    [[ $port == 22 ]] || label="[$host]:$port"
    # Pin a single key. Reconstruct the host field ourselves and discard scan comments.
    key=$(LC_ALL=C ssh-keyscan -v -T 10 -p "$port" -t ed25519,ecdsa,rsa "$host" 2>"$work/errors" |
        awk '$3 ~ /^[A-Za-z0-9+\/=]+$/ {keys[$2]=$2 " " $3}
            END {
                if ("ssh-ed25519" in keys) print keys["ssh-ed25519"]
                else if ("ecdsa-sha2-nistp256" in keys) print keys["ecdsa-sha2-nistp256"]
                else if ("ecdsa-sha2-nistp384" in keys) print keys["ecdsa-sha2-nistp384"]
                else if ("ecdsa-sha2-nistp521" in keys) print keys["ecdsa-sha2-nistp521"]
                else if ("ssh-rsa" in keys) print keys["ssh-rsa"]
                else exit 1
            }') || { ssh_scan_failure "$host" "$port"; return 1; }
    fingerprint=$(ssh-keygen -E sha256 -lf - <<< "$key") || { ui_error 'Invalid SSH host key.'; return 1; }
    ui_info "SSH host key for $label  $fingerprint"
    if [[ -e $SSH_KNOWN ]]; then
        if ! cmp -s -- "$SSH_KNOWN" <(printf '%s %s\n' "$label" "$key"); then
            ui_error 'SSH host key changed or the endpoint differs. Verify the server identity before updating the trusted key.'
            return 1
        fi
        return 0
    fi
    ui_info 'Compare this fingerprint with the server console or ask its administrator over a trusted channel.'
    confirm 'Does the fingerprint match? Trust this host key?' || return 1
    (set -C; printf '%s %s\n' "$label" "$key" > "$SSH_KNOWN") ||
        { ui_error 'Cannot save the approved host key.'; return 1; }
}

ssh_probe() {
    local name=$1 server=$2 path=${3:-} connect=${4:-10} role=${5:-destination} diagnostic rc
    ssh_storage || return 1
    managed_ssh "$name" "$server" "$connect" || { ui_error "$SSH_ERROR"; return 1; }
    local -a cmd=(timeout -k 5 "$((connect+10))" ssh "${SSH_FLAGS[@]}" -- "$SSH_HOST")
    if [[ $role == source ]]; then
        diagnostic=$("${cmd[@]}" "$SSH_SOURCE_CHECK" <<< "$path" 2>&1)
        rc=$?
    elif [[ -n $path ]]; then
        diagnostic=$("${cmd[@]}" bash -s -- check "$path" < "$LIB/remote.sh" 2>&1)
        rc=$?
    else
        diagnostic=$("${cmd[@]}" true </dev/null 2>&1)
        rc=$?
    fi
    if (( rc )); then
        ssh_failure "$name" "$rc" "$diagnostic"
        ui_error "$SSH_ERROR"
        return 1
    fi
    if [[ $role == source ]]; then ui_success "Remote source is readable and rsync is available: $path"; return 0
    elif [[ -n $path ]]; then ui_success 'Remote destination is accessible and writable.'
    else ui_success 'Passwordless SSH authentication verified.'; fi
    ui_warning 'SSH backups require rsync on the remote server. SSH copies also require Bash and GNU coreutils.'
}

ssh_install_key() (
    # Older ssh-copy-id scripts reject -F. Apply it only to their ssh calls so
    # local SSH configuration cannot redirect the installation or add identities.
    # The child Bash running ssh-copy-id calls this exported function.
    # shellcheck disable=SC2317
    ssh() { command ssh -F /dev/null "$@"; }
    export -f ssh
    unset SSH_AUTH_SOCK SSH_ASKPASS DISPLAY
    HOME=$work SSH_ASKPASS_REQUIRE=never bash "$(type -P ssh-copy-id)" \
        -i "$SSH_KEY.pub" "${SSH_OPTIONS[@]}" "$SSH_HOST"
)

ssh_add() {
    local name host port user server
    prompt 'Connection name >'
    case $answer in :c|:b) return 1 ;; esac
    name=$answer
    if ! [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$ ]]; then
        ui_error 'Use 1-63 ASCII letters, digits, _ or -, starting with a letter or digit.'; return 1
    fi
    if jq -e --arg n "$name" '.ssh_connections[$n]!=null' <<< "$draft" >/dev/null ||
        [[ " ${removed_ssh[*]} " == *" $name "* ]]; then
        ui_error 'Connection name already in use or pending removal.'; return 1
    fi
    prompt 'Remote hostname or IP address >'
    case $answer in :c|:b) return 1 ;; esac
    host=$answer
    prompt 'Remote SSH port [22] >'
    case $answer in :c|:b) return 1 ;; esac
    port=${answer:-22}
    number_ok "$port" 1 65535 || { ui_error 'Use an SSH port between 1 and 65535.'; return 1; }
    port=$((10#$port))
    prompt 'Remote username >'
    case $answer in :c|:b) return 1 ;; esac
    user=$answer
    server=$(jq -cn --arg n "$name" --arg h "$host" --arg u "$user" --argjson p "$port" \
        '{($n):{host:$h,username:$u,port:$p}}' | inspect ssh_connections 2>/dev/null | jq -ce '.[]') ||
        { ui_error 'Invalid SSH host or username.'; return 1; }
    if [[ ${1:-} == offline ]]; then
        ui_warning 'Offline definition only. Use SSH Connections > 5 to install and verify keys before running.'
    else
        ssh_setup "$name" "$server" || return 1
    fi
    change --arg n "$name" --argjson server "$server" '.ssh_connections[$n]=$server'
    selected_ssh=$name
    ui_success 'SSH connection added to the draft. Choose Save configuration to keep it.'
}

ssh_setup() {
    local name=$1 server=$2 host port tool
    host=$(jq -r '.host' <<< "$server")
    port=$(jq -r '.port // 22' <<< "$server")
    for tool in ssh ssh-keygen ssh-keyscan ssh-copy-id timeout; do
        command -v "$tool" >/dev/null || { ui_error "Missing required tool $tool."; return 1; }
    done
    ssh_storage && check_original || return 1
    ssh_paths "$name" create || { ui_error "$SSH_ERROR"; return 1; }
    ssh_key_pair "$name" || { ui_error 'Cannot create or verify the dedicated ED25519 key pair. Check existing files.'; return 1; }
    ssh_trust_host "$host" "$port" || return 1
    managed_ssh "$name" "$server" || { ui_error "$SSH_ERROR"; return 1; }
    # ssh-copy-id needs scratch space under ~/.ssh even in the read-only editor image.
    mkdir -p -- "$work/.ssh" || return 1
    ui_section 'SSH Authentication Setup'
    ui_warning 'The remote server must have rsync installed for SSH backups to work.'
    ui_info 'SSH copies also require Bash and GNU coreutils on the remote server.'
    ui_info "You may need the remote user's password once to install the public key."
    ui_info 'BackupEverything does not read, store, or log your password.'
    ui_info 'The standard SSH client handles the prompt directly. The container does not store your password.'
    ui_info 'Future backups use the dedicated key. Cancelling later cannot revoke a key already installed.'
    confirm 'Continue with SSH setup?' || return 1
    if ! ssh_install_key; then
        ui_error 'Public key installation failed. Verify any host key change independently before retrying.'
        ui_info "If password login is disabled, ask the remote administrator to authorize $SSH_KEY.pub."
        return 1
    fi
    ui_success 'Public key installed.'
    ssh_probe "$name" "$server"
}

ssh_remove() {
    ssh_select || return 1
    if jq -e --arg n "$selected_ssh" 'any(.jobs[]; .source_connection==$n) or
        any((.defaults,.jobs[]) | .copies[]?; .connection==$n)' <<< "$draft" >/dev/null; then
        ui_error 'Connection is in use. Remove references in jobs and defaults first.'; return 1
    fi
    ssh_storage || return 1
    ssh_paths "$selected_ssh" remove || { ui_error "$SSH_ERROR"; return 1; }
    ui_warning "Saving will remove '$selected_ssh' from YAML and id_ed25519, id_ed25519.pub and known_hosts from $SSH_DIR."
    ui_warning "This does not revoke the remote key. Remove it separately from the remote user's authorized_keys."
    confirm 'Remove this local SSH connection?' || return 1
    removed_ssh+=("$selected_ssh")
    change --arg n "$selected_ssh" 'del(.ssh_connections[$n])'
    ui_info 'Removal pending. Save the draft to apply it.'
}

# Called only after a successful, locked configuration replacement.
remove_saved_ssh_files() {
    local name
    for name in "${removed_ssh[@]}"; do
        if ssh_paths "$name" remove && rm -f -- "$SSH_KEY" "$SSH_KEY.pub" "$SSH_KNOWN"; then
            if [[ -d $SSH_DIR ]]; then rmdir -- "$SSH_DIR" 2>/dev/null || ui_warning "Other files left in $SSH_DIR."; fi
            ui_success "Removed local SSH connection '$name'."
        else ui_warning "Configuration saved. Check remaining files for '$name' manually."; fi
    done
    removed_ssh=()
}

ssh_menu() {
    local selected_ssh
    while :; do
        ui_section 'SSH Connections'
        option 1 'List SSH connections'; option 2 'Add SSH connection'
        option 3 'Test SSH connection'; option 4 'Remove SSH connection'
        option 5 'Set up keys for an existing connection'; option 6 'Define SSH connection offline'
        option 0 Back
        prompt 'Select >'
        case $answer in
            1) ssh_list ;;
            2) ssh_add ;;
            3) ssh_select && ssh_probe "$selected_ssh" "$(jq -c --arg n "$selected_ssh" '.ssh_connections[$n]' <<< "$draft")" ;;
            4) ssh_remove ;;
            5) ssh_select && ssh_setup "$selected_ssh" "$(jq -c --arg n "$selected_ssh" '.ssh_connections[$n]' <<< "$draft")" ;;
            6) ssh_add offline ;;
            0|:b|:c) return 0 ;;
            *) invalid ;;
        esac
    done
}

choose_copy_connection() {
    local key=$1 selected_ssh
    ssh_select copy || return 1
    if [[ -z $selected_ssh ]]; then
        put_string "$key.destination" "$answer"
        unset_field "$key.connection"
    else
        put_string "$key.connection" "$selected_ssh"
        if [[ $(value "$key.destination") != /* ]]; then unset_field "$key.destination"; fi
        field "$key.destination" 'Remote destination directory' remote_path yes || return 1
    fi
}
copy_item() {
    local key=$1 kind=${2:-} copy connection server
    local -a controls=()
    if [[ $(at "$key") == null ]]; then
        if [[ -z $kind ]]; then
            prompt 'Copy type (1 local filesystem, 2 remote SSH) >'
            case $answer in 1) kind=directory ;; 2) kind=remote ;; :b|:c) return 1 ;; *) invalid; return 1 ;; esac
        fi
        field "$key.name" "Copy name" identifier yes || return 1
        if [[ $kind == remote ]]; then choose_copy_connection "$key" || return 1
        else field "$key.destination" "Copy destination" "$kind" yes || return 1; fi
    elif [[ $(at "$key.connection") == null && $(value "$key.destination") == /* ]]; then kind=directory
    else kind=remote; fi
    if [[ $kind == remote ]]; then
        ui_info "Named connections check the existing remote directory on Back. Legacy SSH requires separate key and host setup."
        ui_info 'Compress sends a verified tar.gz. Plain rsync follows sync.delete and ignores retention.'
        controls=('connect_timeout_seconds|Connection timeout|number:1:300|Default 10 seconds.' \
            'transfer_timeout_seconds|Transfer timeout|number:1:86400|Default 3600 seconds.' \
            'compress|Compress before transfer|bool|Default yes. Choose no for plain rsync.' \
            'connection|Select SSH connection|connection')
    else
        controls=("$force_control" "$mount_control")
    fi
    while :; do
        form "Copy / $kind" "$key" 'name|Copy name|identifier!' "destination|Destination|$kind!" \
            "$retention_control" "$reserve_control" "${controls[@]}" || return 1
        if section_valid copy "$key"; then
            copy=$(at "$key" | inspect copy) || return 1
            connection=$(jq -r '.connection // empty' <<< "$copy")
            [[ -n $connection ]] || return 0
            server=$(jq -c --arg n "$connection" '.ssh_connections[$n]' <<< "$draft")
            ssh_probe "$connection" "$server" "$(jq -r '.destination' <<< "$copy")" \
                "$(jq -r '.connect_timeout_seconds' <<< "$copy")" && return 0
        fi
        ui_error "Fix the copy or cancel with :c."
    done
}
list_item() {
    local list=$1 key=$1.$2 original_draft=$draft materialized rc
    materialize "$list"
    materialized=$draft
    case $list in
        *.sources)
            if [[ $(value "${list%.sources}.source_connection") ]]; then
                if [[ $(at "$key") == '{'* ]]; then key+=.path; fi
                field "$key" 'Remote source directory' source_directory yes
            else short_item "$key" path; fi ;;
        *.exclude) field "$key" "Exclusion pattern" text yes ;;
        *.copies) copy_item "$key" ;;
        *_commands) short_item "$key" command ;;
    esac
    rc=$?
    if [[ $materialized == "$draft" && $draft != "$original_draft" ]]; then
        draft=$original_draft
        refresh
    fi
    return "$rc"
}
move_item() {
    local list=$1 length=$2 from to
    (( length > 1 )) || { ui_info "At least two entries are needed."; return; }
    ask_number "Move item" 1 "$length" || return 1
    from=$((answer-1))
    ask_number "To position" 1 "$length" || return 1
    to=$((answer-1))
    materialize "$list"
    change --arg key "$list" --argjson a "$from" --argjson b "$to" "$path_filter"'
        getpath($p) as $list | ($list|del(.[$a])) as $rest |
        setpath($p;$rest[:$b]+[$list[$a]]+$rest[$b:])'
    ui_success "Draft order updated."
}
list_editor() {
    local list=$1 length item num
    case $list in
        *.exclude) ui_info 'Literal rsync patterns, for example .git/, *.tmp or /cache/***' ;;
        *.copies) ui_info 'Local copies require archiving. SSH copies can send a temporary tar.gz or plain files.' ;;
        *_commands)
            ui_warning 'Commands run locally unless you select an endpoint under Execution location. Use :m for multiline input.'
            ui_info 'Continuing a failed pre-command gives at best partial status. A failed post-command still fails the job and skips retention.' ;;
    esac
    while :; do
        ui_section "List / $list"
        show_values "$list"
        length=0
        while IFS= read -r item; do
            option "$((++length))" "$item"
        done < <(at "$list" "$view" | jq -r --arg k "$list" '.[] |
            if ($k|endswith("_commands")) then "<command hidden>  "+(if type=="object" then .run_on//"local" else "local" end)
            elif type=="string" then . elif has("path") then .path
            else .name+"  "+(if .connection then .connection+":" else "" end)+.destination end')
        option a 'Add'; option r 'Remove'; option m 'Move'
        [[ $list == *.sources ]] || option x 'Clear list (explicit [])    :i  Inherit list'
        option 0 'Back'
        prompt "Number to edit or action >"
        case $answer in
            :c) return 1 ;;
            0|:b)
                if [[ $list == *.sources && $length == 0 ]]; then ui_error "Add at least one source or cancel."; continue; fi
                return 0 ;;
            a) transaction list_item "$list" "$length" ;;
            r)
                (( length )) || { ui_info "List is empty."; continue; }
                ask_number "Remove item" 1 "$length" || continue
                num=$((answer-1))
                materialize "$list"; unset_field "$list.$num"; ui_success "Entry removed from draft." ;;
            m) move_item "$list" "$length" ;;
            x|:u|:i)
                [[ $list != *.sources ]] || { invalid; continue; }
                if [[ $answer == x ]]; then put "$list" '[]'; ui_success "List cleared in the draft."
                else unset_field "$list"; ui_info "Using inherited list."; fi ;;
            *)
                number_ok "$answer" 1 "$length" || { invalid; continue; }
                transaction list_item "$list" "$((10#$answer-1))" ;;
        esac
    done
}


job_list() {
    local name enabled cron num=0 shade
    while IFS=$'\t' read -r name enabled cron; do
        ((++num))
        if [[ $enabled == true ]]; then shade=$green enabled=ENABLED; else shade=$dim enabled=DISABLED; fi
        printf ' %3d. %s  %s%s%s\n      %s  (%s)\n' "$num" "$name" "$shade" "$enabled" "$reset" "$(schedule_text "$cron")" "$cron"
    done < <(jq -r '.jobs[]|[.name,.enabled,.schedule]|@tsv' <<< "$view")
}
summary() {
    local job=$1 cron
    cron=$(value "$job.schedule")
    ui_info "$(schedule_text "$cron") ($cron) in $(value timezone)"
    ui_info "Direction: $(value "$job.direction")   Local mirror: $(value "$job.destination")"
    show_values "$job.name" "$job.enabled" "$job.sync.delete" "$job.archive.enabled" "$job.archive.retention_count"
    at "$job" "$view" | jq -r '
        .source_connection as $id |
        (.sources[]|(if $id then "   Remote source      "+$id+":" else "   Local source       " end)
          +(if type=="string" then . else .path end)),
        (("pre_commands","post_commands") as $k | .[$k][] |
          "   "+$k+"  "+(if type=="object" then .run_on//"local" else "local" end)),
        (if .archive.enabled and .archive.directory then "   Archive            "+.archive.directory else empty end),
        (.copies[]|"   Copy               "+.name+"  "+(if .connection then .connection+":" else "" end)+.destination+
           (if .compress==false then " (rsync)" else " (tar.gz)" end))'
}
redacted() {
    jq 'walk(if type=="object" then
          (if has("pre_commands") then .pre_commands |= map("<hidden>") else . end) |
          (if has("post_commands") then .post_commands |= map("<hidden>") else . end) |
          (if has("sentinel") then .sentinel.value="<hidden>" else . end)
        else . end)' | yq -M -P -p=json -o=yaml '.'
}
delete_job() {
    ui_warning "Removing this job leaves existing mirrors, archives and historical data on disk."
    confirm "Delete $(value "$1.name") from the draft?" || return 1
    unset_field "$1"
    ui_success "Job removed from the draft."
}
choose_direction() {
    local key=$1 mode=${2:-edit} selected_ssh count choice
    ui_section 'Select backup direction'
    option 1 'Local backup'
    option 2 'Push - local mirror and SSH copy'
    option 3 'Pull - remote directories to a local mirror'
    option 0 'Cancel'
    if [[ $mode == new ]]; then ui_info 'Or enter the first local source path directly.'; fi
    prompt 'Direction >'
    choice=$answer
    case $choice in
        :b) return 2 ;;
        :c|0) return 1 ;;
        /*)
            if [[ $mode != new || /$answer/ == */./* || /$answer/ == */../* ||
                -z ${answer//\//} || $answer == *[[:cntrl:]]* ]]; then
                ui_error 'Use an absolute data path without dot segments.'; return 1
            fi
            path_hint "$answer" path
            put_string "$key.sources.0" "$answer"
            return 0 ;;
        1|3)
            if at "$key.copies" "$view" | jq -e 'any(.[]; .connection or (.destination|startswith("/")|not))' >/dev/null; then
                confirm 'Exclude SSH copies from this job? Local copies and other jobs will be kept.' || return 1
                materialize "$key.copies"
                change --arg key "$key.copies" "$path_filter"'setpath($p;
                    getpath($p) | map(select(.connection==null and (.destination|startswith("/")))))'
            fi
            if [[ $choice == 3 ]]; then
                ssh_select source || return 1
                put_string "$key.source_connection" "$selected_ssh"
                ui_info 'All source directories are remote. Use 18 in job settings to test access.'
                return 0
            fi ;;
        2)
            if [[ $(value "$key.direction") != push ]]; then
                materialize "$key.copies"
                count=$(at "$key.copies" | jq length)
                copy_item "$key.copies.$count" remote || return 1
            fi ;;
        *) invalid; return 1 ;;
    esac
    if [[ $(value "$key.source_connection") ]]; then
        ui_warning 'Sources now refer to local paths. Review paths and command locations before saving.'
        unset_field "$key.source_connection"
        unset_field "$key.connect_timeout_seconds"
        unset_field "$key.transfer_timeout_seconds"
    fi
    return 0
}

test_pull_sources() {
    local key=$1 name server connect path
    name=$(value "$key.source_connection")
    [[ -n $name ]] || { ui_error 'Choose a pull source first.'; return 1; }
    server=$(jq -c --arg n "$name" '.ssh_connections[$n]' <<< "$draft")
    connect=$(value "$key.connect_timeout_seconds")
    while IFS= read -r path; do
        ssh_probe "$name" "$server" "$path" "${connect:-10}" source || return 1
    done < <(at "$key.sources" | jq -r '.[] | if type=="string" then . else .path end')
}

job_editor() {
    local key=$1 mode=${2:-edit} name
    while :; do
        if [[ $key == defaults ]]; then
            ui_section 'Default job settings'
            ui_info "Overrides in individual jobs take precedence."
        else
            name=$(value "$key.name")
            ui_section "Backup job / $name"
            summary "$key"
            show_values "$key.force"
        fi
        if [[ $key == defaults ]]; then show_values "$key.enabled"; fi
        show_values "$key.preserve_path" "$key.run_on_startup"
        [[ $key == defaults ]] || option 1 'Name'
        option 2 'Enabled'
        if [[ $key != defaults ]]; then
            option 3 'Schedule'; option 4 'Sources'; option 5 'Mirror destination'
        fi
        option 6 'Preserve source paths'; option 7 'Run on startup'; option 8 'Exclusions'
        option 9 'Synchronization'; option 10 'Archive settings'; option 11 'Local and SSH copies'
        option 12 'Pre-backup commands'; option 13 'Post-backup commands'; option 14 'Mirror mount protection'
        if [[ $key != defaults ]]; then
            option 15 'Allow mirror creation (force)'; option 16 'View effective job'
            option 17 'Backup direction / SSH source'
            if [[ $(value "$key.source_connection") ]]; then option 18 'Test SSH and remote source directories'; fi
            [[ $mode == edit ]] && option d 'Delete job'
        fi
        option 0 'Back'
        prompt "Select (:c cancels section) >"
        if [[ $key == defaults && $answer =~ ^(1|3|4|5|15|16|17|18|d)$ ]]; then invalid; continue; fi
        case $answer in
            1) ui_warning "Renaming affects selection, archive names and retention matching, MQTT topics and status history. No migration occurs."
               field "$key.name" "Job name" job yes ;;
            2) if [[ $mode == clone ]]; then ui_info "Enable the clone after adding it and reviewing its paths."
               else field "$key.enabled" Enabled bool; fi ;;
            3) schedule_editor "$key.schedule" ;;
            4) transaction list_editor "$key.sources" ;;
            5) field "$key.destination" "Mirror destination" directory yes ;;
            6) ui_info "Disabled uses basenames only. Old mirror subtrees remain."
               field "$key.preserve_path" "Preserve paths" bool ;;
            7) ui_warning "Enabled jobs with this setting run at every service start."
               field "$key.run_on_startup" "Run on startup" bool ;;
            8) transaction list_editor "$key.exclude" ;;
            9) transaction sync_editor "$key" ;;
            10) transaction archive_editor "$key" ;;
            11) transaction list_editor "$key.copies" ;;
            12) transaction list_editor "$key.pre_commands" ;;
            13) transaction list_editor "$key.post_commands" ;;
            14) transaction mount_editor "$key" ;;
            15) ui_info "The backup may create this missing destination under a writable bind. No directory is created here."
                field "$key.force" "Allow creation" bool ;;
            16) if validate_draft; then at "$key" "$effective" | redacted; fi ;;
            17) transaction choose_direction "$key" ;;
            18) test_pull_sources "$key" ;;
            d) if [[ $mode == edit ]] && delete_job "$key"; then return 0; fi ;;
            0|:b) return 0 ;; :c) return 1 ;; *) invalid ;;
        esac
    done
}

wizard_sources() {
    local key=$1 n remote
    n=$(at "$key" | jq 'length')
    if (( n == 0 )); then
        choose_direction "${key%.sources}" new || return $?
        n=$(at "$key" | jq 'length')
    fi
    remote=$(value "${key%.sources}.source_connection")
    if (( n == 0 )); then
        if [[ -n $remote ]]; then
            field "$key.0" "Remote source directory on $remote" source_directory yes || return $?
        else
            field "$key.0" "First local source file or directory" path yes || return $?
        fi
        n=1
    fi
    while :; do
        at "$key" | jq -r '.[]|if type=="string" then . else .path end'
        prompt "Another source path, e to edit, Enter to finish >"
        case $answer in
            '') return 0 ;; :b) return 2 ;; :c) return 1 ;;
            e) transaction list_editor "$key"; n=$(at "$key" | jq 'length') ;;
            /*)
                if [[ /$answer/ == */./* || /$answer/ == */../* || -z ${answer//\//} || $answer == *[[:cntrl:]]* ]]; then
                    ui_error "Use an absolute data path without dot segments."; continue
                fi
                [[ -n $remote ]] || path_hint "$answer" path
                put_string "$key.$n" "$answer"; ((++n)); ui_success "Source added to draft." ;;
            *) ui_error "Enter an absolute path." ;;
        esac
    done
}
wizard() {
    local from=${2:-} step=1 rc key=jobs.$1 mode=new
    local -a labels=('' 'Job name' Schedule 'Source paths' 'Destination' Review)
    if [[ -n $from ]]; then
        mode=clone
        change --argjson i "$from" '.jobs += [(.jobs[$i] | del(.name,.destination) | .enabled=false)]'
        ui_warning "Clones start disabled. Give the clone its own mirror and review archive and copy destinations under Advanced."
    else
        change '.jobs += [{sources:[]}]'
    fi
    while :; do
        ui_section "CREATE BACKUP JOB / Step $step of 5 - ${labels[step]}"
        case $step in
            1) field "$key.name" "Unique job name" job yes ;;
            2) schedule_editor "$key.schedule" ;;
            3) wizard_sources "$key.sources" ;;
            4) ui_info "Use an independent mirror. Advanced option 15 allows creation at run time."
               field "$key.destination" "Local mirror destination" directory yes ;;
            5)
                summary "$key"
                ui_info "Omitted settings inherit defaults. Use a for archives and retention (10), hooks (12/13) and direction (17)."
                prompt "Add job to draft? (y / a advanced / :b back / n cancel) >"
                case $answer in
                    :c|n|N) return 1 ;;
                    :b) step=4; continue ;;
                    a) transaction job_editor "$key" "$mode"; continue ;;
                    y|Y|yes)
                        if ! validate_draft; then
                            ui_info "Review advanced options or go back to correct this job."
                            continue
                        fi
                        ui_success "Job '$(value "$key.name")' added to the draft."
                        return 0 ;;
                    *) invalid; continue ;;
                esac ;;
        esac
        rc=$?
        if (( rc == 2 && step > 1 )); then
            ((--step))
        elif (( rc != 0 )); then return 1
        else
            ui_success "Step $step complete. ${labels[step]} ready."
            if [[ -n $from && $step == 1 ]]; then step=4; else ((++step)); fi
        fi
    done
}
manage_jobs() {
    local length
    while :; do
        ui_section 'BACKUP JOBS'
        job_list
        length=$(jq '.jobs|length' <<< "$draft")
        option a 'Add new job'; option c 'Clone existing job'; option m 'Move job'; option 0 'Back'
        prompt "Job number or action >"
        case $answer in
            0|:b) return 0 ;; :c) return 1 ;;
            a) transaction wizard "$length" ;;
            c)
                (( length )) || { ui_info "Add a job first."; continue; }
                ask_number "Clone job" 1 "$length" && transaction wizard "$length" "$((answer-1))" ;;
            m) move_item jobs "$length" ;;
            *)
                number_ok "$answer" 1 "$length" || { invalid; continue; }
                transaction job_editor "jobs.$((10#$answer-1))" ;;
        esac
    done
}
preview() {
    local i length
    while :; do
        ui_section 'Preview configuration and changes'
        option 1 'Raw draft YAML (includes command text)'
        option 2 'Changes since opening or saving'
        option 3 'Effective runtime configuration (redacted)'
        option 4 'Job summaries'
        option 0 'Back'
        prompt "Preview >"
        case $answer in
            1) if confirm "Display potentially sensitive raw YAML?"; then
                   if render "$work/check"; then cat "$work/check"; else ui_error "Cannot render draft safely."; fi
               fi ;;
            2) changes ;;
            3) if validate_draft; then redacted <<< "$effective"; fi ;;
            4) length=$(jq '.jobs|length' <<< "$draft")
               for ((i=0;i<length;i++)); do summary "jobs.$i"; done ;;
            :c|:b|0) return 0 ;; *) invalid ;;
        esac
    done
}

ui_header() {
    local name total enabled status='No unsaved changes'
    if has_changes; then status='Unsaved changes'; fi
    IFS=$'\t' read -r name total enabled < <(jq -r '[.name,(.jobs|length),([.jobs[]|select(.enabled)]|length)]|@tsv' <<< "$view")
    ui_section 'BACKUPEVERYTHING  /  Configuration Editor'
    printf ' Configuration  %s%s%s\n Project        %s%s%s\n Backend        %s\n' "$white" "$file" "$reset" "$white" "$name" "$reset" "$backend"
    printf ' Backup jobs    %d configured / %d enabled\n Status         %s\n Validation     %s\n' "$total" "$enabled" "$status" "$validation"
    ui_section 'MAIN MENU'
    option 1 'General settings'; option 2 'Scheduler settings'; option 3 'Logging settings'
    option 4 'MQTT settings'; option 5 'Default job settings'; option 6 'Manage backup jobs'
    option 7 'Validate configuration'; option 8 'Preview configuration and changes'
    option 9 'Save configuration'; option 10 'SSH Connections'; option 0 'Exit'
    # Keep the actual outcome visible next to the prompt, even on a short terminal.
    if [[ -n $save_error ]]; then
        ui_error "Configuration NOT saved. $save_error"
        ui_info "Your draft is still open. Choose 8 to review it before exiting."
    fi
    if [[ $windows_mount == yes || $save_error == *'Private access'* ]]; then
        ui_warning "Saving requires Unix permissions. On WSL, use a directory under your Linux home."
        if [[ $container == yes ]]; then
            ui_info "For the main Compose files, set BACKUP_CONFIG_DIR on the host before starting the editor."
        else
            ui_info "Use --config with a path on a Linux filesystem."
        fi
    fi
    save_error=
}
exit_menu() {
    if ! has_changes; then exit 0; fi
    ui_warning "You have unsaved configuration changes."
    option 1 'Save and exit'; option 2 'Discard changes and exit'; option 3 'Return to main menu'
    prompt "Select >"
    case $answer in
        1) save && exit 0 ;;
        2) ui_info "Changes discarded."; exit 0 ;;
        3|:b|:c) ui_info "Draft retained." ;; *) invalid ;;
    esac
}
main() {
    local program
    program=$(realpath -e -- "${BASH_SOURCE[0]}") || exit 3
    home=${program%/*}
    container=no color=yes file='' work='' stage='' save_error='' windows_mount=no
    removed_ssh=()
    if [[ $program == /usr/local/bin/backup-config && -f /app/scripts/backup.sh ]]; then container=yes; fi
    while (( $# )); do
        case $1 in
            --config)
                [[ $# -ge 2 && -z $file && -n $2 && $2 != --* ]] || { usage >&2; exit 2; }
                file=$2; shift ;;
            --no-color) color=no ;;
            --help|-h) usage; exit 0 ;;
            *) usage >&2; exit 2 ;;
        esac
        shift
    done
    init_ui
    if [[ -z $file ]]; then
        if [[ $container == yes ]]; then file=/config/config.yaml; else file=$home/config.yaml; fi
    fi
    [[ $file != *[[:cntrl:]]* && $file != */ ]] || fail "Invalid configuration path."
    # Check components before lexical normalization can hide a symlink/..
    # traversal. realpath -m also follows symlinks in existing parents.
    local resolved
    resolved=$(realpath -m -- "$file") || exit 1
    file=$(realpath -ms -- "$file") || exit 1
    [[ $resolved == "$file" ]] || fail "Configuration paths must not traverse symlinks."
    directory=${file%/*}
    directory=${directory:-/}
    [[ -d $directory && -x $directory && $(realpath -e -- "$directory") == "$directory" && ! -L $file ]] ||
        fail "Use an existing accessible directory and a configuration path without symlinks."
    case ${file##*/} in .env|.env.*|*compose*.yaml|*compose*.yml) fail "Select a backup configuration file." ;; esac
    backend_setup
    # A read-only early hint on DrvFS. The actual permission check happens on Save.
    local mount_options
    mount_options=$(findmnt -rn -T "$directory" -o OPTIONS 2>/dev/null) || mount_options=
    if [[ $mount_options == *aname=drvfs* && $mount_options != *metadata* ]]; then
        windows_mount=yes
    fi
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    work=$(mktemp -d /tmp/backup-config.XXXXXXXX) || fail "A writable /tmp is required."
    load_document
    refresh
    ui_info "Enter keeps a value. 0 returns from a menu. :b back, :c cancel section."
    ui_info ":u unset, :i inherit. Double a leading colon for a literal token."
    while :; do
        ui_header
        prompt "Select an option >"
        case $answer in
            1) transaction general ;; 2) transaction scheduler ;; 3) transaction logging ;;
            4) transaction mqtt_editor ;; 5) transaction job_editor defaults ;; 6) transaction manage_jobs ;;
            7) validate_draft ;; 8) preview ;; 9) save ;; 10) ssh_menu ;; 0|:b|:c) exit_menu ;;
            *) invalid ;;
        esac
    done
}
main "$@"
