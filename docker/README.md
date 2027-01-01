# `Dockerfile.thornbots`

The Thornbots layer over Isaac ROS 4.6 on ROS 2 Jazzy, built by `isaac-ros-cli`
on its `realsense` layer, with our eight packages in `/workspaces/ros2_ws`.

## Building

On the host, once per clone, then build and start:

```bash
src/isaac_ros_common/scripts/setup_workspace.sh
export ISAAC_ROS_WS=~/workspaces/isaac_ros-jazzy   # the workspace holding this src/
isaac-ros activate --build-local
```

Without `setup_workspace.sh`'s links the CLI starts a stock image. Sibling
workspaces share `../scripts/.build_image_layers.yaml`, so rerun it in the
workspace you are about to build. **`isaac-ros activate` exits 0 even when the
build fails: read the output.**

The image tag hashes the Dockerfiles and apt build args, **not package sources**,
so after a package edit `activate` starts the old image. To bake the edit in:

```bash
docker rmi nvcr.io/nvidia/isaac/ros:isaac_ros-realsense-thornbots_<hash>-amd64
isaac-ros activate --build-local
```

The build context is `src/` and copies the checked-out submodules, **uncommitted
edits included**; an old gitlink builds old code. Touching one package rebuilds
all eight; while working on one, `colcon build` in the container.

## Building the robots' image

### Pulling from GitHub Container Registry

Publication, tags and authentication: [robot registry](../../docs/CI.md#robot-registry).
The `main` image is `ghcr.io/thornbots/isaac-ros:main-arm64-jetpack`. Robots pull a
tested image while online, then build their checkout as an offline overlay:

```sh
src/isaac_ros_common/scripts/pull_robot_image.sh   # or a tag: sha-<workspace-SHA>-arm64-jetpack
src/isaac_ros_common/scripts/build_robot_overlay.sh --check
sudo systemctl stop thornbots
src/isaac_ros_common/scripts/build_robot_overlay.sh
```

Models, maps and logs stay on the host. Only the [startup service](../../isaac-ros-startup/README.md)
uses the pinned image and overlay, not `isaac-ros activate`.

- **The overlay must match the image.** `.robot-image` pins the image (a failed
  pull or check keeps the old one). `.robot-overlay-image` records the image of the
  last successful overlay build; startup refuses to run unless it equals
  `.robot-image`. `.robot-overlay.lock` means a build is running: remove a stale
  one only after checking.
- **Compatibility.** `--check` compares `docker/` (except Markdown), the eight
  `package.xml` files and the packages' `rust/Cargo.lock` files with the image. On a mismatch, pull a matching tag or publish
  a new image. It can't see CLI base-layer changes: after changing the CLI release
  or base configuration, pull a newly published image.
- **Engines.** After a base update that changes TensorRT or CUDA, regenerate the
  cached engine from the ONNX; colcon doesn't.
- **Old images** are tagged `thornbots-robot-base:<image-ID>`; remove one only when
  no workspace pins it.
- **Don't move the workspace** or reuse another checkout's `build/` and `install/`:
  the symlink install holds absolute paths.
- **Offline.** Check and build never pull or install. Crates come from the image's
  `/opt/cargo`, so a changed `Cargo.lock` needs a new image. Set `ISAAC_AGENT_GPU=none`
  on a build host without a GPU.
- **A new package** must be added to every package list: `--packages-select` in
  `Dockerfile.thornbots`, `packages` and `paths` in `scripts/robot_overlay_build.sh`
  (run by `build_robot_overlay.sh`) and `PACKAGES` in `scripts/robot_image_contract.py`.

### Host mounts on a robot

**Credentials.** `isaac-ros activate` reads `/etc/isaac-ros-cli/.isaac_ros_dev-dockerargs`,
whose stock version mounts `~/.ssh`, `~/.aws`, `~/.cache`, `~/.config`,
`~/.gitconfig` and `~/.bash_history` into a `--privileged` container.
`jetson_setup.sh` empties it on every Jetson it sets up (keeping
`.isaac_ros_dev-dockerargs.stock`), so run Git on the host. The boot service
mounts only the workspace and logs from home (`thornbots-start.sh`). On a robot
set up earlier, or to undo:

```sh
cd /etc/isaac-ros-cli
# Empty it (then exit and re-activate any running CLI container):
[ ! -s .isaac_ros_dev-dockerargs ] ||
    sudo mv .isaac_ros_dev-dockerargs .isaac_ros_dev-dockerargs.stock
sudo install -m 644 /dev/null .isaac_ros_dev-dockerargs
# Undo, until jetson_setup.sh runs again:
sudo mv .isaac_ros_dev-dockerargs.stock .isaac_ros_dev-dockerargs
```

For one path for one user, put its `-v` line in `~/.isaac_ros_dev-dockerargs`. The
CLI always mounts `~/.Xauthority`, shell startup files, `/tmp` and the SSH agent
socket if `SSH_AUTH_SOCK` is set (withhold it with `env -u SSH_AUTH_SOCK isaac-ros activate`).
A short mount list limits accidents, not a hostile process.

### Emergency local image build and shipping

Only when no compatible registry image exists. Build from the commit the robots
run: the tag ignores sources, so an old tree ships under the right name.
`DRY_RUN=1` prints the tags.

- **On a robot**, on wall power: `src/isaac_ros_common/scripts/build_robot_image.sh`.
  The first run installs the CLI and needs `uv` on `PATH`. After a power cut, rerun;
  finished steps are kept.
- **On an Apple Silicon Mac** with colima: `build_robot_image.sh ts-nano-sentry ts-nano-hero`.
- **On `archlinux`** (x86, QEMU, shipping untested): install `qemu-user-static
  qemu-user-static-binfmt`, then `SEED_FROM=blaises-mini build_robot_image.sh ts-nano-sentry`
  to copy base layers from the Mac mini instead of building librealsense under QEMU.

It ships through a local registry (`thornbots-registry`, port 5055) that each robot
pulls from over `ssh -R`. Then run `isaac-ros activate` on the robot without
`--build-local`.

## Shell discovery

Interactive shells get the container's `ROS_DOMAIN_ID` (else the build arg),
`rmw_fastrtps_cpp`, the setup files and a DDS profile from `dds_env.sh`. A shell
must share the stack's `ROS_DOMAIN_ID`. With `THORNBOTS_REMOTE_DDS=true` it uses
`/etc/fastdds/profile.xml` (Tailscale peers); otherwise the stack's user (`admin`,
else root; `THORNBOTS_STACK_USER` overrides) gets shared memory plus loopback UDP
and others loopback UDP only. `ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST` is not
enough: it reaches only participants 0-31. On a big stack use
`ros2 node list --no-daemon --spin-time 10`. Test, as root in your container:

```bash
scripts/dexec.sh -r -- bash src/isaac_ros_common/tests/check_shell_discovery.sh
```

## Remote DDS payload limit

With the Tailscale DDS profile, keep messages at or below **8,000 bytes**: larger
ones become many IP fragments, and losing one loses the sample. Nothing enforces
it and it doesn't guarantee delivery. Keep bulk topics local. Best-effort, TCP,
1,200-byte UDP messages and larger receive buffers were tried on a lossy link and
none qualified as a replacement.

## Constraints

- `Dockerfile.thornbots` rosdep step: keep `--skip-keys` for `realsense2_camera`,
  `realsense2_camera_msgs` and `librealsense2`, or apt replaces the CLI's
  librealsense build.
- `FASTDDS_REFRESH`: Fast DDS below 2.14.8 crashes on malformed packets; bump the
  value to rerun the upgrade.
- `sim` is not in the image: run `sudo isaac_ros_common/docker/scripts/install-sim.sh`
  once in a fresh container before its first sim launch.

## Directory name vs. ROS package name

Four differ: `ros2_dji_serial_bridge` is `dji_serial_bridge`,
`Realsense_ROI_Depth_Rectifier` is `roi_depth_query`,
`realsense-yolov8-nitros-bridge` is `realsense_yolov8_nitros_bridge`, `nav_pkg` is
`thornbots_nav`.

# `Dockerfile.mac`

arm64 for Apple Silicon, without Isaac ROS, CUDA or YOLO, for `sim` and the
benches. Dependencies only: mount the workspace, build inside, watch in Foxglove.

```sh
brew install colima docker docker-buildx
colima start --vm-type vz --cpu 10 --memory 24 --disk 120
# add "cliPluginsExtraDirs": ["/opt/homebrew/lib/docker/cli-plugins"] to ~/.docker/config.json
cd <workspace>/src
docker buildx build --load -t thornbots-mac -f isaac_ros_common/docker/Dockerfile.mac .
docker run -d --name isaac_ros_jazzy_container --restart unless-stopped --shm-size=2g \
    -v <workspace>:/workspaces/isaac_ros-dev thornbots-mac
docker exec -it isaac_ros_jazzy_container bash
colcon build --symlink-install --packages-up-to sim
```

Mount the git checkout, not a copy. That container is the user's; agents use
[their own](../../.claude/skills/isaac-ros-docker/SKILL.md#your-own-container).
`isaac_ros_common/scripts/mac-keepalive.sh` (tmux session `keepalive`) restarts
the container or colima when they stop and shares Foxglove (8765) on the Mac's
Tailscale IP.

# Windows (WSL2)

Untested end to end; needs x86_64 with an NVIDIA GPU. In an admin PowerShell, then
reboot and open **Ubuntu 24.04** once to create your user:

```powershell
wsl --install -d Ubuntu-24.04
winget install -e --id Docker.DockerDesktop
nvidia-smi          # GPU and a current Windows driver
```

Install only the Windows NVIDIA driver, never a Linux one inside WSL. Create
`%USERPROFILE%\.wslconfig` (not `.wslconfig.txt`), then `wsl --shutdown`:

```ini
[wsl2]
memory=24GB
networkingMode=mirrored
```

In Docker Desktop enable **Use the WSL 2 based engine**, WSL integration for
**Ubuntu-24.04**, and **Enable host networking** (DDS needs `--network host`).

In Ubuntu, check `nvidia-smi` and `docker run --rm --gpus all ubuntu nvidia-smi`.
Clone on WSL's filesystem, never under `/mnt/c` or with Git for Windows (CRLF and
symlinks break):

```bash
sudo apt-get update && sudo apt-get install -y git curl usbutils
mkdir -p ~/workspaces/isaac_ros-jazzy && cd ~/workspaces/isaac_ros-jazzy
git clone --recurse-submodules https://github.com/Thornbots/thornbots_workspace.git src
curl -LsSf https://astral.sh/uv/install.sh | sh && source ~/.local/bin/env
src/isaac_ros_common/scripts/install_isaac_ros_cli.sh
src/isaac_ros_common/scripts/setup_workspace.sh
echo 'export ISAAC_ROS_WS=~/workspaces/isaac_ros-jazzy' >> ~/.bashrc && source ~/.bashrc
touch ~/.Xauthority     # else Docker creates it as a directory
isaac-ros activate --build-local
```

If rviz or gz fail to open, launch with `foxglove:=true` and use `ws://localhost:8765`.
USB devices reach WSL through
[usbipd-win](https://learn.microsoft.com/en-us/windows/wsl/connect-usb)
(admin PowerShell: `winget install usbipd`, `usbipd bind --busid <id>` once per
device, `usbipd attach --wsl --busid <id>` after each replug). RealSense over usbip
is unreliable: use a Linux host for camera work.
