#!/usr/bin/env bash
# Runs in build_robot_overlay.sh's container, with no network and a clean environment.
set -eo pipefail
cd /workspaces/isaac_ros-dev
source /opt/ros/jazzy/setup.bash
export MAKEFLAGS=-j2
# The image already holds every crate the Cargo.lock files name.
export CARGO_HOME=/opt/cargo CARGO_NET_OFFLINE=true CARGO_BUILD_JOBS=2
# The Orins' GPU is sm_87.
export CUDACXX=/usr/local/cuda/bin/nvcc
export PATH="/usr/local/cuda/bin:$PATH"
packages=(sllidar_ros2 dji_serial_bridge roi_depth_query rf2o_laser_odometry
    sentry_localization thornbots_nav thornbots_pkg realsense_yolov8_nitros_bridge)
paths=(src/sllidar_ros2 src/ros2_dji_serial_bridge src/Realsense_ROI_Depth_Rectifier
    src/rf2o_laser_odometry src/sentry_localization src/nav_pkg src/thornbots_pkg
    src/realsense-yolov8-nitros-bridge)
colcon build --parallel-workers 2 --symlink-install --base-paths "${paths[@]}" --packages-select "${packages[@]}" \
    --cmake-args -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF -DCMAKE_CUDA_ARCHITECTURES=87
source install/local_setup.bash
for package in "${packages[@]}"; do
    prefix="$(ros2 pkg prefix "$package")"
    [[ "$prefix" == "/workspaces/isaac_ros-dev/install/$package" ]] || {
        echo "Overlay prefix mismatch: $package resolved to $prefix" >&2; exit 1;
    }
done
