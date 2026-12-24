#!/usr/bin/env bash
# Shared by the editor and backup runner. Only the editor may request creation.
ssh_paths() {
    local name=$1 mode=${2:-check} dir item
    SSH_ERROR="Missing or unsafe SSH storage for '$name'. Check the data mount and ownership."
    [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$ && $DATA_DIR == /* ]] || return 1
    SSH_DIR=$DATA_DIR/ssh/$name
    SSH_KEY=$SSH_DIR/id_ed25519
    SSH_KNOWN=$SSH_DIR/known_hosts
    path_without_links "$SSH_DIR" || return 1
    # OpenSSH expands tokens and parses quotes even in a single -o argument.
    if [[ $SSH_DIR == *[[:cntrl:]]* || $SSH_DIR == *[\"\'\\\$%\`]* ]]; then
        SSH_ERROR="Unsupported special character in the SSH storage path for '$name'."
        return 1
    fi
    if [[ $mode == create ]]; then
        mkdir -p -- "$DATA_DIR" || return 1
    fi
    for dir in "$DATA_DIR/ssh" "$SSH_DIR"; do
        if [[ ! -e $dir && $mode == create ]]; then
            mkdir -m 700 -- "$dir" || return 1
        fi
        if [[ -e $dir ]]; then
            [[ -d $dir && ! -L $dir && -O $dir && $(stat -c %a -- "$dir") == 700 ]] ||
                { SSH_ERROR="Check ownership and mode 0700 on the SSH directories for '$name'."; return 1; }
        fi
    done
    for item in "$SSH_KEY" "$SSH_KEY.pub" "$SSH_KNOWN"; do
        [[ ! -L $item ]] || return 1
        [[ ! -e $item ]] || [[ -f $item && -O $item && $(stat -c %h -- "$item") == 1 ]] || return 1
    done
    [[ $mode != remove ]] || return 0
    [[ ! -e $SSH_KEY-cert.pub && ! -L $SSH_KEY-cert.pub ]] || return 1
    if [[ -e $SSH_KEY && $(stat -c %a -- "$SSH_KEY") != 600 ]]; then
        SSH_ERROR="Invalid private key permissions for '$name'. Require mode 0600."
        return 1
    fi
    if [[ $mode == check ]]; then
        [[ -s $SSH_KEY && -r $SSH_KEY ]] || { SSH_ERROR="Missing private key for '$name'."; return 1; }
        [[ -s $SSH_KEY.pub && -r $SSH_KEY.pub ]] || { SSH_ERROR="Missing public key for '$name'."; return 1; }
        [[ -s $SSH_KNOWN && -r $SSH_KNOWN ]] || { SSH_ERROR="Missing trusted host key for '$name'."; return 1; }
    fi
}

managed_ssh() {
    local name=$1 server=$2 connect=${3:-10} known_host
    SSH_ERROR="Missing SSH connection '$name'."
    [[ -n $server && $server != null ]] || return 1
    ssh_paths "$name" || return 1
    SSH_HOST=$(jq -er '.username+"@"+.host' <<< "$server") || return 1
    SSH_PORT=$(jq -er '.port // 22' <<< "$server") || return 1
    known_host=$(jq -er '.host' <<< "$server") || return 1
    [[ $SSH_PORT == 22 ]] || known_host="[$known_host]:$SSH_PORT"
    # ssh-keyscan stores the approved key type. Restrict negotiation to it so
    # a server offering multiple types cannot select an unpinned ECDSA key.
    SSH_HOSTKEY_ALGORITHMS=$(ssh-keygen -F "$known_host" -f "$SSH_KNOWN" 2>/dev/null |
        awk '$2 ~ /^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa)$/ {print $2}' |
        sort -u | paste -sd, -) || return 1
    [[ -n $SSH_HOSTKEY_ALGORITHMS ]] || {
        SSH_ERROR="No supported trusted host key found for '$name'."
        return 1
    }
    # Keep shared options portable to older ssh-copy-id versions (-p and -o).
    SSH_OPTIONS=(-p "$SSH_PORT" -o "ConnectTimeout=$connect"
        -o 'IdentitiesOnly=yes' -o 'IdentityAgent=none' -o 'StrictHostKeyChecking=yes'
        -o "HostKeyAlgorithms=$SSH_HOSTKEY_ALGORITHMS"
        -o 'GlobalKnownHostsFile=/dev/null' -o "UserKnownHostsFile=\"$SSH_KNOWN\""
        -o 'UpdateHostKeys=no' -o 'ClearAllForwardings=yes' -o "IdentityFile=\"$SSH_KEY\"")
    SSH_FLAGS=(-F /dev/null "${SSH_OPTIONS[@]}" -oBatchMode=yes -oPreferredAuthentications=publickey
               -oServerAliveInterval=10 -oServerAliveCountMax=2)
}

# SSH joins command arguments as shell text. Send the literal path on stdin,
# separate from this fixed login-shell command. No remote Bash or GNU tools.
# shellcheck disable=SC2016
SSH_SOURCE_CHECK='
    command -v rsync >/dev/null 2>&1 || exit 45
    IFS= read -r path || exit 44
    [ -d "$path" ] && [ -r "$path" ] && [ -x "$path" ] || exit 44
    while [ -n "$path" ]; do
        [ ! -L "$path" ] || exit 44
        path=${path%/*}
    done
'

# Translate only recognizable client diagnostics. Never forward arbitrary server text to MQTT.
ssh_failure() {
    local name=$1 rc=$2 message=$3
    SSH_FAILURE_CODE=COPY_FAILED
    case $rc in
        43) SSH_FAILURE_CODE=DESTINATION_NOT_WRITABLE
            SSH_ERROR="Remote directory for '$name' must exist, be writable and searchable. Check for symlinks or conflicting files." ;;
        44) SSH_FAILURE_CODE=SOURCE_NOT_FOUND
            SSH_ERROR="Remote source for '$name' must be a readable, searchable directory without symlink components." ;;
        45) SSH_FAILURE_CODE=RSYNC_FAILED
            SSH_ERROR="rsync is missing from the SSH user's PATH on '$name'." ;;
        124) SSH_FAILURE_CODE=REMOTE_UNREACHABLE
            SSH_ERROR="SSH operation timed out for '$name'." ;;
        255)
            case $message in
                *'Host key verification failed'*|*'REMOTE HOST IDENTIFICATION HAS CHANGED'*|*'host key is known'*)
                    SSH_ERROR="SSH host key verification failed for '$name'. Verify the server identity before changing the trusted key." ;;
                *'Permission denied'*|*'Authentication failed'*|*'no mutual signature'*)
                    SSH_ERROR="Passwordless SSH authentication failed for '$name'. Check the remote user's authorized_keys and test the connection." ;;
                *'timed out'*|*'Connection refused'*|*'No route to host'*|*'Could not resolve'*|*'unreachable'*)
                    SSH_FAILURE_CODE=REMOTE_UNREACHABLE
                    SSH_ERROR="SSH server unreachable or connection timed out for '$name'. Check host and port." ;;
                *) SSH_ERROR="SSH failed for '$name' (exit 255). Use SSH Connections > Test SSH connection." ;;
            esac ;;
        *) SSH_ERROR="SSH operation failed for '$name' (exit $rc)." ;;
    esac
}
