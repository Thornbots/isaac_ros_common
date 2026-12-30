#!/usr/bin/env bash
# Sourced; sets CONTAINER and CONTAINER_USER (root where the image has no admin user).

_CONFIG="$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../.isaac-ros-cli/config.yaml"
CONTAINER="${ISAAC_ROS_CONTAINER:-$(sed -n "s/^ *container_name: *['\"]\{0,1\}\([^'\" #]*\).*/\1/p" "$_CONFIG" 2>/dev/null || true)}"
CONTAINER="${CONTAINER:-isaac_ros_dev_container}"

container_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]
}

CONTAINER_USER=admin
if container_running "$CONTAINER" && ! docker exec "$CONTAINER" id -u admin >/dev/null 2>&1; then
    CONTAINER_USER=root
fi
