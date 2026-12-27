#!/usr/bin/env bash
# agent_container.sh -- one throwaway Isaac ROS container per agent task.
#
#   agent_container.sh up    <task> [-w SRC] [-e EVIDENCE] [-c CPUS] [-m MEM] [-i IMAGE] [-d DOMAIN] [-p ARTIFACT_ROOT] [-n] [-z] [-r] [-T] [-F]
#   agent_container.sh run   <task> [same options] -- <cmd...>   # up, run, down (trap)
#   agent_container.sh down  <task>
#   agent_container.sh env   <task>      # export lines for dexec.sh/smoke.sh
#   agent_container.sh ls
#   agent_container.sh clean [-t HOURS] [-n]   # stale labelled containers only
#
# Container isaac-agent-<task>, labelled thornbots.agent=<task>, is made from
# the image the user's container runs (laptop) or thornbots-mac (Mac mini).
# Isolation is enforced here, not by convention:
#   - ROS_DOMAIN_ID (100-199) and GZ_PARTITION (agent-<task>-<domain>) are
#     allocated under a lock and refused when any labelled container has them;
#     sim's MCB PTY link derives from both (/tmp/mcb_emulator_pty-<part>-<dom>).
#   - bridge network, private IPC, no published ports, not privileged: the
#     user's host-network container and other agents cannot see its sockets.
#   - DDS stays on the machine. The container env has THORNBOTS_REMOTE_DDS=false
#     and THORNBOTS_FOXGLOVE=false; dexec.sh then gives shells
#     ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST and no peers profile, and launches
#     start no Foxglove bridge. -T turns remote DDS on (cable profile with the
#     robots' Tailscale peers) and -F Foxglove, for tasks that test them.
#   - On Colima that is also enforced in the VM: forwarded bridge traffic to
#     100.64.0.0/10 (Tailscale) is dropped by a THORNBOTS-AGENT chain that a
#     systemd unit re-creates after every Docker start, so it survives
#     `colima stop/start`. -T lifts it for this task only, on a dedicated
#     bridge. The user's host-network container never crosses that chain.
#   - mounts: SRC at .../isaac_ros-dev/src (default: the checkout holding this
#     script; refused if it is $ISAAC_ROS_WS/src or already mounted by another
#     agent), optional EVIDENCE at /evidence, and per-task build/install/log
#     volumes. Nothing else from the host.
#   - -c/-m (or ISAAC_AGENT_CPUS/ISAAC_AGENT_MEM) cap CPU and memory.
# ISAAC_AGENT_GPU=none skips NVIDIA runtime injection for hosts without it.
# On Linux, an image without the robot entrypoint (the ros-ci image) runs as root.
# -p persists build/install/log in ARTIFACT_ROOT at canonical workspace paths;
# -n disables networking, -z executes without shell/ROS setup, --pull never.
# -r mounts source read-only, including a shared robot checkout for checks.
# Persistent mode permits the robot shared workspace; callers serialize builds.
# Never touches an unlabelled container, notably isaac_ros_jazzy_container.
# On macOS (the mini) `up` starts Colima if needed and `down`/`clean` stop it
# when no container is left running. bash 3.2 compatible.
set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DEXEC="$SELF/dexec.sh"
LABEL=thornbots.agent
LOCK=/tmp/thornbots-agent.flock
DOM_MIN=100
DOM_MAX=199
OS="$(uname -s)"

die() { echo "agent_container.sh: $*" >&2; exit 1; }
say() { echo "agent_container.sh: $*" >&2; }

if [ "$OS" = Darwin ]; then
    export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
    [ -n "${DOCKER_HOST:-}" ] || [ ! -S "$HOME/.colima/default/docker.sock" ] \
        || export DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"
fi

HELD=0
RUN_MODE=0
CLEAN_EXEC=0
AGENT_USER=root
RETAIN_OWNED=0
INVOCATION=""
OWN_CONTAINER=""
OWN_VOLUMES=()
OWN_COLIMA=0
OWN_NETWORK=""
RUN_PID=""
# A kernel lock on fd 9, dropped when its holders exit, so a lock is never stale.
# The file stays; never delete it. Read-only open lets other users lock it too.
# Children that outlive us (colima's daemons) must not inherit fd 9.
lock() {
    local i=0 rc
    [ -e "$LOCK" ] || (umask 022 && : >>"$LOCK") || die "cannot create lock $LOCK"
    exec 9<"$LOCK" || die "cannot open lock $LOCK"
    while :; do
        rc=0
        # One second per try, so traps still run while we wait.
        if [ "$OS" = Darwin ]; then lockf -s -t 1 9 || rc=$?
        else flock -E 75 -w 1 9 || rc=$?; fi
        [ "$rc" -ne 0 ] || break
        [ "$rc" -eq 75 ] || die "cannot lock $LOCK (exit $rc)"
        i=$((i + 1)); [ "$i" -lt 1800 ] || die "lock $LOCK still held after 30 min"
    done
    HELD=1
}
unlock() { [ "$HELD" -eq 0 ] || exec 9<&-; HELD=0; return 0; }

colima_up() {
    [ "$OS" = Darwin ] || return 0
    command -v colima >/dev/null || die "colima not found"
    colima status >/dev/null 2>&1 9<&- \
        || { say "starting colima"; OWN_COLIMA=1; colima start >&2 9<&- || die "colima start failed"; }
    [ -z "${DOCKER_HOST:-}" ] && [ -S "$HOME/.colima/default/docker.sock" ] \
        && export DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"
    return 0
}

# Install in the VM, not its ephemeral iptables state. Docker start/restart
# runs the unit after Docker recreates DOCKER-USER; Colima boots Docker normally.
colima_guard() {
    [ "$OS" = Darwin ] || return 0
    colima ssh -- sudo sh -s 9<&- <<'GUARD' || die "cannot install Colima DDS egress guard"
set -eu
cat >/usr/local/sbin/thornbots-agent-guard <<'SCRIPT'
#!/bin/sh
set -eu
iptables -w -N THORNBOTS-AGENT 2>/dev/null || true
iptables -w -C THORNBOTS-AGENT -d 100.64.0.0/10 -j DROP 2>/dev/null || \
    iptables -w -A THORNBOTS-AGENT -d 100.64.0.0/10 -j DROP
for iface in docker0 br+; do
    iptables -w -C DOCKER-USER -i "$iface" -j THORNBOTS-AGENT 2>/dev/null || \
        iptables -w -I DOCKER-USER 1 -i "$iface" -j THORNBOTS-AGENT
done
SCRIPT
chmod 755 /usr/local/sbin/thornbots-agent-guard
cat >/etc/systemd/system/thornbots-agent-guard.service <<'UNIT'
[Unit]
Description=Block bridged agent traffic to Tailscale CGNAT
After=docker.service
PartOf=docker.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/thornbots-agent-guard
[Install]
WantedBy=docker.service
UNIT
systemctl daemon-reload
systemctl enable thornbots-agent-guard.service >/dev/null
systemctl start thornbots-agent-guard.service
GUARD
}

# Caller holds the lock, so a concurrent `up` cannot land between check and stop.
# A failed `docker ps` says nothing about other agents' containers: keep the VM.
colima_stop_if_idle() {
    [ "$OS" = Darwin ] || return 0
    colima status >/dev/null 2>&1 9<&- || return 0
    local running
    if ! running="$(docker ps -q)"; then
        say "colima left running: cannot list containers"
    elif [ -n "$running" ]; then
        say "colima left running: other containers are up"
    else
        say "no containers running: stopping colima"; colima stop >&2 9<&-
    fi
}

valid_task() { printf '%s' "$1" | grep -Eq '^[a-z0-9][a-z0-9-]{0,39}$'; }
cname() { echo "isaac-agent-$1"; }
label_of() { docker inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null; }

# Domains/partitions taken by any labelled container (running or not) plus the
# ROS_DOMAIN_ID env of every running one.
taken() { # field: domain|partition
    local c
    docker ps -aq --filter "label=$LABEL" | while read -r c; do label_of "$c" "thornbots.$1"; done
    if [ "$1" = domain ]; then
        docker ps -q | while read -r c; do
            docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" | sed -n 's/^ROS_DOMAIN_ID=//p'
        done
    fi
}

pick_image() {
    [ -n "${1:-}" ] && { echo "$1"; return; }
    [ "$OS" = Darwin ] && { echo thornbots-mac; return; }
    local img
    img="$(docker inspect -f '{{.Config.Image}}' isaac_ros_jazzy_container 2>/dev/null || true)"
    [ -n "$img" ] || img="$(docker images --format '{{.CreatedAt}}|{{.Repository}}:{{.Tag}}' \
        | grep 'thornbots.*amd64' | sort -r | head -1 | cut -d'|' -f2)"
    [ -n "$img" ] || die "no thornbots image found; pass -i IMAGE"
    echo "$img"
}

# The robot image creates `admin` in its entrypoint; other Linux images, such as
# ghcr.io/thornbots/isaac-ros:ros-ci-*, have neither and run as root like the Mac's.
ROBOT_ENTRYPOINT=/usr/local/bin/scripts/workspace-entrypoint.sh
has_robot_entrypoint() { # image
    local rc=0
    docker run --rm --pull never --network none --entrypoint /usr/bin/test "$1" -x "$ROBOT_ENTRYPOINT" || rc=$?
    [ "$rc" -le 1 ] || die "cannot inspect image $1 (exit $rc)"
    return "$rc"
}

remove_task() { # task; removes container + volumes, only if labelled for this task
    local task="$1" c v
    c="$(cname "$task")"
    if docker inspect "$c" >/dev/null 2>&1; then
        [ "$(label_of "$c" "$LABEL")" = "$task" ] || die "$c is not a labelled agent container; refusing"
        docker rm -f -v "$c" >/dev/null
    fi
    if [ "$(docker network inspect -f '{{index .Labels "thornbots.agent"}}' "$c-dds" 2>/dev/null)" = "$task" ]; then
        docker network rm "$c-dds" >/dev/null || die "cannot remove task DDS network"
    fi
    for v in build install log; do
        [ "$(docker volume inspect -f "{{index .Labels \"$LABEL\"}}" "$c-$v" 2>/dev/null)" = "$task" ] \
            && docker volume rm -f "$c-$v" >/dev/null
    done
    return 0
}

cmd_down() {
    local task="${1:-}"; valid_task "$task" || die "usage: down <task>"
    lock; remove_task "$task"; say "removed $(cname "$task")"; colima_stop_if_idle; unlock
}

# EXIT cleanup is scoped to a random creation label, never to a reusable task.
# Names are recorded before API calls so a failed/interrupted create is covered.
cleanup_invocation() {
    local rc=$? v id removed=0
    trap - EXIT
    trap '' INT TERM HUP
    if [ -n "$RUN_PID" ]; then
        kill -TERM "$RUN_PID" 2>/dev/null || true
    fi
    if [ "$RETAIN_OWNED" -eq 0 ]; then
        [ "$HELD" -eq 1 ] || lock
        if [ -n "$OWN_CONTAINER" ] && \
            [ "$(label_of "$OWN_CONTAINER" thornbots.invocation)" = "$INVOCATION" ]; then
            id="$(docker inspect -f '{{.Id}}' "$OWN_CONTAINER")"
            [ -z "$id" ] || { docker rm -f -v "$id" >/dev/null; removed=1; }
        fi
        if [ -n "$OWN_NETWORK" ] && [ "$(docker network inspect -f '{{index .Labels "thornbots.invocation"}}' "$OWN_NETWORK" 2>/dev/null)" = "$INVOCATION" ]; then
            docker network rm "$OWN_NETWORK" >/dev/null || say "could not remove task DDS network"
        fi
        for v in ${OWN_VOLUMES[@]+"${OWN_VOLUMES[@]}"}; do
            if [ "$(docker volume inspect -f '{{index .Labels "thornbots.invocation"}}' "$v" 2>/dev/null)" = "$INVOCATION" ]; then
                docker volume rm -f "$v" >/dev/null; removed=1
            fi
        done
        if [ "$removed" -eq 1 ] || [ "$OWN_COLIMA" -eq 1 ]; then colima_stop_if_idle; fi
    fi
    unlock
    exit "$rc"
}

cmd_up() {
    local task="${1:-}"; valid_task "$task" || die "task must match [a-z0-9][a-z0-9-]{0,39}"
    shift
    local src="" ev="" cpus="${ISAAC_AGENT_CPUS:-}" mem="${ISAAC_AGENT_MEM:-}" image="" dom="" artifacts="" network=bridge source_mode=rw allow_dds=0 foxglove=false opt
    OPTIND=1
    while getopts "w:e:c:m:i:d:p:nzrTF" opt; do
        case "$opt" in
            w) src="$OPTARG" ;; e) ev="$OPTARG" ;; c) cpus="$OPTARG" ;; m) mem="$OPTARG" ;;
            i) image="$OPTARG" ;; d) dom="$OPTARG" ;;
            p) artifacts="$OPTARG" ;; n) network=none ;; z) CLEAN_EXEC=1 ;; r) source_mode=ro ;; T) allow_dds=1 ;; F) foxglove=true ;; *) die "bad option" ;;
        esac
    done
    src="$(cd "${src:-$SELF/../..}" && pwd -P)" || die "source dir missing"
    [ -d "$src/isaac_ros_common" ] || die "$src is not a workspace src/ checkout"
    local shared="${ISAAC_ROS_WS:-$HOME/workspaces/isaac_ros-jazzy}/src"
    [ "$source_mode" != ro ] && [ -z "$artifacts" ] && [ -d "$shared" ] && [ "$src" = "$(cd "$shared" && pwd -P)" ] \
        && die "refusing the user's shared workspace $shared: use your own worktree (-w)"
    if [ -n "$ev" ]; then mkdir -p "$ev"; ev="$(cd "$ev" && pwd -P)"; fi
    if [ -n "$artifacts" ]; then
        mkdir -p "$artifacts" || die "cannot create artifact root"
        artifacts="$(cd "$artifacts" && pwd -P)"
        for opt in build install log; do mkdir -p "$artifacts/$opt" || die "cannot create artifacts"; done
    fi
    image="$(pick_image "$image")"

    local c; c="$(cname "$task")"
    lock
    trap cleanup_invocation EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    colima_up
    colima_guard
    [ "$allow_dds" -eq 0 ] || [ "$OS" = Darwin ] || die "-T is only supported on Colima"
    [ "$allow_dds" -eq 0 ] || [ "$network" = bridge ] || die "-T cannot be combined with -n"
    docker inspect "$c" >/dev/null 2>&1 \
        && { local state; state="$(state_of "$c")"; unlock; die "$c already exists, ${state:-state unknown} (task name in use; 'down $task' if it is yours)"; }
    # Same checkout under two agents would share build state and edits.
    local other
    other="$(docker ps -aq --filter "label=$LABEL" | while read -r x; do
        [ "$(label_of "$x" thornbots.src)" = "$src" ] && echo "$x"
        if [ -n "$artifacts" ]; then
            [ "$(label_of "$x" thornbots.artifacts)" = "$artifacts" ] && echo "$x"
        fi
        done | head -1)"
    [ -z "$other" ] || { unlock; die "$src or its artifact root is already mounted by an agent container ($other)"; }

    local part used d start
    used="$(taken domain)"
    if [ -n "$dom" ]; then
        printf '%s' "$dom" | grep -Eq '^[0-9]+$' && [ "$dom" -ge 2 ] && [ "$dom" -le 232 ] \
            || { unlock; die "domain must be 2-232"; }
        printf '%s\n' "$used" | grep -qx "$dom" && { unlock; die "ROS_DOMAIN_ID $dom is in use by another container"; }
    else
        start=$(( $(printf '%s' "$task" | cksum | cut -d' ' -f1) % (DOM_MAX - DOM_MIN + 1) ))
        for d in $(seq 0 $((DOM_MAX - DOM_MIN))); do
            dom=$(( DOM_MIN + (start + d) % (DOM_MAX - DOM_MIN + 1) ))
            printf '%s\n' "$used" | grep -qx "$dom" || break
            dom=""
        done
        [ -n "$dom" ] || { unlock; die "no free ROS_DOMAIN_ID in $DOM_MIN-$DOM_MAX; run 'clean'"; }
    fi
    part="agent-$task-$dom"
    taken partition | grep -qx "$part" && { unlock; die "GZ_PARTITION $part in use"; }

    local now v token_dir
    now="$(date +%s)"
    for v in build install log; do
        docker volume inspect "$c-$v" >/dev/null 2>&1 && die "volume $c-$v already exists; refusing reuse"
    done
    token_dir="$(mktemp -d /tmp/thornbots-invocation.XXXXXXXXXX)" || die "cannot allocate invocation ID"
    INVOCATION="${token_dir##*/}"; rmdir "$token_dir"
    for v in build install log; do
        [ -z "$artifacts" ] || continue
        OWN_VOLUMES+=("$c-$v")
        docker volume create --label "$LABEL=$task" --label "thornbots.created=$now" \
            --label "thornbots.invocation=$INVOCATION" "$c-$v" >/dev/null || die "volume create failed"
        [ "$(docker volume inspect -f '{{index .Labels "thornbots.invocation"}}' "$c-$v")" = "$INVOCATION" ] \
            || die "volume $c-$v is not owned by this invocation"
    done
    if [ "$allow_dds" -eq 1 ]; then
        # A distinct bridge name keeps this exception scoped to the task's network.
        local bridge_name
        bridge_name="ta$(printf '%s' "$INVOCATION" | cksum | awk '{print $1}')"
        OWN_NETWORK="$c-dds"
        docker network create --driver bridge --opt "com.docker.network.bridge.name=$bridge_name" \
            --label "$LABEL=$task" --label "thornbots.invocation=$INVOCATION" "$OWN_NETWORK" >/dev/null \
            || die "cannot create task DDS network"
        network="$OWN_NETWORK"
    fi
    local args=(run --pull never --network "$network" -d --init --name "$c" --shm-size=2g
        --label "$LABEL=$task" --label "thornbots.invocation=$INVOCATION" --label "thornbots.domain=$dom" --label "thornbots.partition=$part"
        --label "thornbots.src=$src" --label "thornbots.artifacts=$artifacts" --label "thornbots.created=$now"
        -e "ROS_DOMAIN_ID=$dom" -e "GZ_PARTITION=$part"
        -e "THORNBOTS_ROS_DOMAIN_ID=$dom" -e "THORNBOTS_GZ_PARTITION=$part"
        -e "THORNBOTS_REMOTE_DDS=$([ "$allow_dds" -eq 1 ] && echo true || echo false)"
        -e "THORNBOTS_FOXGLOVE=$foxglove"
        -v "$src:/workspaces/isaac_ros-dev/src:$source_mode")
    for v in build install log; do
        if [ -n "$artifacts" ]; then
            args+=(-v "$artifacts/$v:/workspaces/isaac_ros-dev/$v")
        else
            args+=(-v "$c-$v:/workspaces/isaac_ros-dev/$v")
        fi
    done
    [ -z "$ev" ] || args+=(-v "$ev:/evidence")
    [ -z "$cpus" ] || args+=(--cpus "$cpus")
    [ -z "$mem" ] || args+=(--memory "$mem")
    if [ "$OS" != Darwin ]; then
        args+=(-v /etc/localtime:/etc/localtime:ro)
        if has_robot_entrypoint "$image"; then
            AGENT_USER=admin
            args+=(-e HOST_USER_UID="$(id -u)" -e HOST_USER_GID="$(id -g)" --entrypoint "$ROBOT_ENTRYPOINT")
        fi
        if [ "${ISAAC_AGENT_GPU:-all}" != none ]; then
            args+=(-e NVIDIA_VISIBLE_DEVICES=all -e NVIDIA_DRIVER_CAPABILITIES=all --gpus all)
        fi
    fi
    args+=("$image" sleep infinity)
    OWN_CONTAINER="$c"
    docker "${args[@]}" >/dev/null || die "docker run failed"
    [ "$(label_of "$c" thornbots.invocation)" = "$INVOCATION" ] || die "container creation ownership mismatch"
    local created_id
    created_id="$(docker inspect -f '{{.Id}}' "$c")" || die "cannot read created container ID"
    [ -n "$created_id" ] || die "empty created container ID"
    OWN_CONTAINER="$created_id"

    local user="$AGENT_USER" i
    for i in $(seq 1 60); do
        docker exec "$OWN_CONTAINER" id -u "$user" >/dev/null 2>&1 && break
        [ "$i" -lt 60 ] || { die "$c never became ready"; }
        sleep 1
    done
    docker exec -u root "$OWN_CONTAINER" chown "$user:$user" /workspaces/isaac_ros-dev/build \
        /workspaces/isaac_ros-dev/install /workspaces/isaac_ros-dev/log >/dev/null || die "volume ownership setup failed"
    unlock
    print_env "$task"
    [ "$RUN_MODE" -eq 1 ] || RETAIN_OWNED=1
    return 0
}

print_env() {
    local task="$1" c; c="$(cname "$task")"
    docker inspect "$c" >/dev/null 2>&1 || die "$c does not exist"
    local dom part; dom="$(label_of "$c" thornbots.domain)"; part="$(label_of "$c" thornbots.partition)"
    echo "container=$c"
    echo "ROS_DOMAIN_ID=$dom"
    echo "GZ_PARTITION=$part"
    echo "MCB_PTY=/tmp/mcb_emulator_pty-$part-$dom"
    echo "src=$(label_of "$c" thornbots.src)"
    echo "export ISAAC_ROS_CONTAINER=$c"
}

cmd_run() {
    local task="${1:-}"; valid_task "$task" || die "usage: run <task> [opts] -- <cmd...>"
    RUN_MODE=1
    shift
    local opts=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do opts+=("$1"); shift; done
    [ "${1:-}" = "--" ] && shift
    [ "$#" -gt 0 ] || die "run: no command"
    cmd_up "$task" ${opts[@]+"${opts[@]}"} || exit 1
    # Bash defers traps during a foreground external command; wait is interruptible.
    if [ "$CLEAN_EXEC" -eq 1 ]; then
        local exec_user="$AGENT_USER" exec_home=/root exec_domain exec_partition
        [ "$exec_user" = root ] || exec_home="/home/$exec_user"
        exec_domain="$(label_of "$OWN_CONTAINER" thornbots.domain)"
        exec_partition="$(label_of "$OWN_CONTAINER" thornbots.partition)"
        docker exec -i -u "$exec_user" --workdir /workspaces/isaac_ros-dev "$OWN_CONTAINER" \
            env -i HOME="$exec_home" PATH=/usr/local/bin:/usr/bin:/bin \
            ROS_DOMAIN_ID="$exec_domain" GZ_PARTITION="$exec_partition" \
            THORNBOTS_ROS_DOMAIN_ID="$exec_domain" THORNBOTS_GZ_PARTITION="$exec_partition" \
            bash --noprofile --norc -c 'exec "$@"' bash "$@" <&0 &
    else
        ISAAC_ROS_CONTAINER="$OWN_CONTAINER" "$DEXEC" -- "$@" <&0 &
    fi
    RUN_PID=$!
    local rc
    wait "$RUN_PID"; rc=$?
    RUN_PID=""
    return "$rc"
}

cmd_ls() {
    docker ps -a --filter "label=$LABEL" --format \
        'table {{.Names}}\t{{.Label "thornbots.domain"}}\t{{.Label "thornbots.partition"}}\t{{.Status}}\t{{.CreatedAt}}'
    echo "volumes:"; docker volume ls -q --filter "label=$LABEL"
}

state_of() { docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null; }

# Removes labelled containers older than HOURS that are stopped or whose only
# processes are init and sleep (plus a ros2 daemon), and labelled volumes older
# than that that have no container.
cmd_clean() {
    local hours=6 dry=0 opt
    OPTIND=1
    while getopts "t:n" opt; do case "$opt" in t) hours="$OPTARG" ;; n) dry=1 ;; *) die "bad option" ;; esac; done
    local now cutoff c task created busy v
    now="$(date +%s)"; cutoff=$((now - hours * 3600))
    lock
    for c in $(docker ps -aq --filter "label=$LABEL"); do
        task="$(label_of "$c" "$LABEL")"; created="$(label_of "$c" thornbots.created)"
        [ "${created:-0}" -lt "$cutoff" ] || continue
        case "$(state_of "$c")" in
            exited|dead|created) ;; # no processes to protect, and `top` always fails
            *)  # A container whose process list cannot be read is kept, never removed.
                busy="$(docker top "$c" -eo pid,args 2>/dev/null)" || { say "keep $task: cannot list processes"; continue; }
                busy="$(printf '%s\n' "$busy" | tail -n +2 | grep -v -e 'sleep infinity' -e 'ros2-daemon' || true)"
                if [ -n "$busy" ]; then say "keep $task: processes running"; continue; fi ;;
        esac
        if [ "$dry" -eq 1 ]; then say "would remove $(cname "$task")"; else remove_task "$task"; say "removed $(cname "$task")"; fi
    done
    for v in $(docker volume ls -q --filter "label=$LABEL"); do
        task="$(docker volume inspect -f "{{index .Labels \"$LABEL\"}}" "$v")"
        created="$(docker volume inspect -f '{{index .Labels "thornbots.created"}}' "$v")"
        docker inspect "$(cname "$task")" >/dev/null 2>&1 && continue
        [ "${created:-0}" -lt "$cutoff" ] || continue
        if [ "$dry" -eq 1 ]; then say "would remove volume $v"; else docker volume rm -f "$v" >/dev/null; say "removed volume $v"; fi
    done
    [ "$dry" -eq 1 ] || colima_stop_if_idle
    unlock
}

sub="${1:-}"; [ "$#" -gt 0 ] && shift
case "$sub" in
    up) cmd_up "$@" ;;
    run) cmd_run "$@" ;;
    down) cmd_down "$@" ;;
    env) valid_task "${1:-}" || die "usage: env <task>"; print_env "$1" ;;
    ls) cmd_ls ;;
    clean) cmd_clean "$@" ;;
    *) sed -n '2,12p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
esac
