#!/bin/bash
# install-sim.sh
#
# Installs `sim`'s dependencies (including gz-sim Harmonic) from its
# package.xml and builds
# the package. Dockerfile.thornbots leaves all of it out on purpose: real
# hardware never launches a sim.
#
# Run once per container (as root / via sudo) after attaching, before using
# `ros2 launch sim sim.launch.py`:
#   sudo isaac_ros_common/docker/scripts/install-sim.sh
set -e

WS=/workspaces/isaac_ros-dev
ROS_SETUP="${ROS_SETUP:-/opt/ros/jazzy/setup.bash}"
source "${ROS_SETUP}"

# Deps come from the manifests, same as Dockerfile.thornbots' rosdep layer.
# --ignore-src covers our own packages, and the realsense keys are skipped
# because the CLI's Dockerfile.realsense builds them from source.
# isaac_ros_common is left out: its upstream packages are unbuilt, and 4.6's
# isaac_ros_test pulls ~3 GB of CUDA torch through python3-torch-pip-shim.
# Without Isaac ROS (Dockerfile.mac) the YOLO bridge's isaac_ros_* keys can't
# resolve either, so it is left out there too.
apt-get update
SKIP_DIRS=(isaac_ros_common)
SKIP_KEYS="realsense2_camera realsense2_camera_msgs"
if [ -d /opt/ros/jazzy/share/isaac_ros_nitros_image_type ]; then
    # Only this image has a custom librealsense that apt's must not join.
    SKIP_KEYS+=" librealsense2"
else
    SKIP_DIRS+=(realsense-yolov8-nitros-bridge)
fi
PKG_DIRS=()
for d in "${WS}"/src/*/; do
    [[ " ${SKIP_DIRS[*]} " == *" $(basename "$d") "* ]] || PKG_DIRS+=("$d")
done
rosdep install -y --from-paths "${PKG_DIRS[@]}" --ignore-src --rosdistro jazzy \
    --skip-keys "${SKIP_KEYS}"
rm -rf /var/lib/apt/lists/*

# Build as the workspace owner, not root: build/ and install/ are bind-mounted
# from the host, and root-owned files there break the next non-root
# `colcon build`. --symlink-install is explicit because sudo's env_reset
# drops the image's COLCON_OPTS. --packages-up-to, since a fresh workspace has
# not built sim's dependency dji_serial_bridge yet.
OWNER_UID=$(stat -c %u "${WS}")
sudo -u "#${OWNER_UID}" bash -c "source '${ROS_SETUP}' \
    && cd '${WS}' && colcon build --symlink-install ${COLCON_OPTS} --packages-up-to sim"
