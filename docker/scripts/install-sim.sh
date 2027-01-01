#!/bin/bash
# Run once per container, as root.
set -e

WS=/workspaces/isaac_ros-dev
ROS_SETUP="${ROS_SETUP:-/opt/ros/jazzy/setup.bash}"
source "${ROS_SETUP}"

# isaac_ros_common is left out: it would pull ~3 GB of CUDA torch. The realsense keys are
# skipped because the CLI builds those from source.
apt-get update
# Images from before the Rust nodes lack the toolchain.
apt-get install -y --no-install-recommends cargo-1.97 rustc-1.97 rustfmt-1.97 rust-1.97-clippy
SKIP_DIRS=(isaac_ros_common)
SKIP_KEYS="realsense2_camera realsense2_camera_msgs"
if [ -d /opt/ros/jazzy/share/isaac_ros_nitros_image_type ]; then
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

# Build as the workspace owner: root-owned files in build/ and install/ break the next build.
# --symlink-install is explicit because sudo drops the image's COLCON_OPTS.
OWNER_UID=$(stat -c %u "${WS}")
sudo -u "#${OWNER_UID}" bash -c "source '${ROS_SETUP}' \
    && cd '${WS}' && colcon build --symlink-install ${COLCON_OPTS} --packages-up-to sim"
