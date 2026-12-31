#!/bin/bash
# dexec.sh [-r] [-d] [-w WORKDIR] -- <command...>: run in $ISAAC_ROS_CONTAINER with the ROS and
# DDS environment. -r: as root. -d: detach, logging to /tmp/dexec_<pid>.log in the container.
# Unlike a login shell it also sources the workspace overlay, so its packages win over ros2_ws.
set -euo pipefail

source "$(dirname "$(realpath "$0")")/container.sh"
USERNAME="$CONTAINER_USER"
WORKDIR="/workspaces/isaac_ros-dev"
DETACH=0

usage() {
    echo "usage: dexec.sh [-r] [-d] [-w WORKDIR] -- <command...>" >&2
    exit 2
}

while getopts "rdw:" opt; do
    case "$opt" in
        r) USERNAME="root" ;;
        d) DETACH=1 ;;
        w) WORKDIR="$OPTARG" ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))

if [ "${1:-}" = "--" ]; then
    shift
fi

if [ "$#" -eq 0 ]; then
    usage
fi

if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" != "true" ]; then
    echo "dexec.sh: container '$CONTAINER' is not running." >&2
    echo "  Create your own:  $(dirname "$0")/agent_container.sh up <task>" >&2
    echo "  then export ISAAC_ROS_CONTAINER=isaac-agent-<task> (see the isaac-ros-docker skill)" >&2
    exit 1
fi

# %q, not "$*": the inner `bash -lc` re-parses this, and unquoted arguments lose their boundaries.
CMD="$(printf '%q ' "$@")"

# PS1 passes /etc/bash.bashrc's interactive guard; stdout is dropped because it prints a banner
# into captures. Older images hardcode ROS_DOMAIN_ID=1 there, so restore the container's own.
DDS_ENV='_f=/workspaces/isaac_ros-dev/src/isaac_ros_common/docker/dds_env.sh; [ -f "$_f" ] || _f=/etc/fastdds/dds_env.sh; if [ -f "$_f" ]; then source "$_f"; else case "${THORNBOTS_REMOTE_DDS:-false}" in 1|true|TRUE|True) ;; *) unset FASTRTPS_DEFAULT_PROFILES_FILE; export ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST ;; esac; fi; unset _f'
SOURCE_ENV="{ _domain=\${ROS_DOMAIN_ID:-}; export PS1='\$ ' && source /etc/bash.bashrc && { [ ! -f /workspaces/ros2_ws/install/setup.bash ] || source /workspaces/ros2_ws/install/setup.bash ; } && { [ ! -f /workspaces/isaac_ros-dev/install/setup.bash ] || source /workspaces/isaac_ros-dev/install/setup.bash ; } ; [ -z \"\$_domain\" ] || export ROS_DOMAIN_ID=\$_domain ; [ -z \"\${THORNBOTS_ROS_DOMAIN_ID:-}\" ] || export ROS_DOMAIN_ID=\$THORNBOTS_ROS_DOMAIN_ID GZ_PARTITION=\$THORNBOTS_GZ_PARTITION ; [ -z \"\${THORNBOTS_REMOTE_DDS+x}\" ] || { $DDS_ENV ; } ; } >/dev/null"

if [ "$DETACH" -eq 1 ]; then
    # $$ expands on the host, so this is also the path inside the container.
    LOG="/tmp/dexec_$$.log"
    docker exec -d -u "$USERNAME" --workdir "$WORKDIR" "$CONTAINER" \
        bash -lc "$SOURCE_ENV && setsid nohup $CMD > $LOG 2>&1 < /dev/null & disown"
    echo "started detached in $CONTAINER (log: $LOG)"
    echo "  read it with:  $0 -- cat $LOG"
    echo "  find the launch pid:  $(dirname "$0")/kill_launch.sh -l"
    echo "  stop it with:  $(dirname "$0")/kill_launch.sh <launch-pid>"
else
    # -i passes piped stdin. In a `while read` loop, add `< /dev/null` or this eats the loop's input.
    exec docker exec -i -u "$USERNAME" --workdir "$WORKDIR" "$CONTAINER" \
        bash -lc "$SOURCE_ENV && $CMD"
fi
