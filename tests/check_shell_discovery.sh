#!/usr/bin/env bash
# check_shell_discovery.sh [localhost]: run as root in your own container with no stack running.
# `many`: 36 nodes, so ids run past 31. `user`: 12 nodes owned by another user. `localhost` uses
# the LOCALHOST range instead of dds_env.sh, and fails both.
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root (dexec.sh -r)" >&2; exit 2; }
MODE="${1:-dds_env}"
REPS="${REPS:-5}"
SPIN="${SPIN:-10}"
DDS_ENV="$(cd "$(dirname "${BASH_SOURCE[0]}")/../docker" && pwd)/dds_env.sh"
NODE=/opt/ros/jazzy/lib/tf2_ros/static_transform_publisher
pids=()
fail=0

stop_stack() {
    [ "${#pids[@]}" -gt 0 ] || return 0
    kill -INT "${pids[@]}" 2>/dev/null
    for _ in 1 2 3 4 5 6; do
        sleep 1; kill -0 "${pids[@]}" 2>/dev/null || break
    done
    kill -KILL "${pids[@]}" 2>/dev/null
    wait "${pids[@]}" 2>/dev/null
    pids=()
}
trap stop_stack EXIT
trap 'exit 130' INT TERM

in_shell() ( # stack user, command
    export THORNBOTS_STACK_USER="$1"; shift
    if [ "$MODE" = localhost ]; then
        unset FASTRTPS_DEFAULT_PROFILES_FILE
        export ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST
    else
        # shellcheck source=/dev/null
        source "$DDS_ENV"
    fi
    exec "$@"
)

check() { # name, node count, stack user
    local name="$1" count="$2" user="$3" i kind seen
    for ((i = 0; i < count; i++)); do
        env -u FASTRTPS_DEFAULT_PROFILES_FILE ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST \
            ROS_LOG_DIR="/tmp/shell_discovery_$user" \
            setpriv --reuid="$user" --regid="$(id -g "$user")" --clear-groups \
            "$NODE" --frame-id a --child-frame-id "b$i" --ros-args \
            -r __node:="probe_$i" -r /tf_static:="/probe_topic_$i" >/dev/null 2>&1 &
        pids+=("$!")
        sleep 0.15
    done
    sleep 5
    for kind in node topic; do
        seen=()
        for ((i = 0; i < REPS; i++)); do
            seen+=("$(in_shell "$user" timeout 60 ros2 "$kind" list --no-daemon \
                --spin-time "$SPIN" 2>/dev/null | grep -c '^/probe_')")
        done
        for i in "${seen[@]}"; do [ "$i" = "$count" ] || fail=1; done
        echo "$MODE $name: ${kind}s seen of $count: ${seen[*]}"
    done
    stop_stack
}

check many 36 root
check user 12 nobody
[ "$fail" = 0 ] && echo PASS || echo FAIL
exit "$fail"
