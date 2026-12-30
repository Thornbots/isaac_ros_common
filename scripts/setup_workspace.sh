#!/bin/bash
# Links our isaac-ros-cli config to where the CLI looks. Run once per clone; safe to re-run.
# The CLI reads .build_image_layers.yaml only outside the workspace, so sibling workspaces share
# that link: re-run from the workspace you build.
set -euo pipefail

REPO="$(realpath "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/..")"
WS="$(realpath "$REPO/../..")"

link() {  # <target> <link-path>
    if [ -e "$2" ] && [ ! -L "$2" ]; then
        echo "setup_workspace.sh: $2 exists and is not a symlink; move it aside" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$2")"
    # BSD ln has no -r.
    ln -sfn "$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], os.path.dirname(sys.argv[2])))' "$1" "$2")" "$2"
    echo "  $2 -> $(readlink "$2")"
}

link "$REPO/scripts" "$WS/scripts"
link "$REPO/.isaac-ros-cli" "$WS/.isaac-ros-cli"
link "$REPO/scripts/.build_image_layers.yaml" "$(dirname "$WS")/scripts/.build_image_layers.yaml"

# The CLI checks <ws>/../scripts/ first, so a config there wins.
if [ -e "$(dirname "$WS")/scripts/.isaac_ros_common-config" ]; then
    echo "setup_workspace.sh: warning: $(dirname "$WS")/scripts/.isaac_ros_common-config" \
         "shadows ours; remove it" >&2
fi
if [ "${ISAAC_ROS_WS:-}" != "$WS" ]; then
    echo "Run the CLI with ISAAC_ROS_WS=$WS (currently '${ISAAC_ROS_WS:-}')."
fi
