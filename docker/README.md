# `Dockerfile.thornbots`

The Thornbots layer over Isaac ROS 4.6 on ROS 2 Jazzy. `isaac-ros-cli` builds the chain `isaac_ros` ->
`realsense` -> `thornbots`; the first two Dockerfiles ship with the CLI. Ours adds the Isaac ROS apt
packages, our eight packages built in `/workspaces/ros2_ws`, the 60 fps RealSense profiles, the DDS
profiles and the rplidar udev rule.

## Building

On the host, once per clone, then build and start:

```bash
src/isaac_ros_common/scripts/setup_workspace.sh
export ISAAC_ROS_WS=~/workspaces/isaac_ros-jazzy   # the workspace holding this src/
isaac-ros activate --build-local
```

`setup_workspace.sh` makes three links, without which the CLI starts a stock image:

| Link | Target in `isaac_ros_common/` |
| --- | --- |
| `<workspace>/scripts` | `scripts/` |
| `<workspace>/.isaac-ros-cli` | `.isaac-ros-cli/` |
| `<workspace>/../scripts/.build_image_layers.yaml` | `scripts/.build_image_layers.yaml` |

Sibling workspaces share the last one, so rerun the script in the workspace you are about to build.

The tag `nvcr.io/nvidia/isaac/ros:isaac_ros-realsense-thornbots_<hash>-<platform>` hashes the three
Dockerfiles and the apt build args, **not the package sources**. After a package edit, `activate` starts
the old image. To bake the edit in, remove that tag and build again:

```bash
docker rmi nvcr.io/nvidia/isaac/ros:isaac_ros-realsense-thornbots_<hash>-amd64
isaac-ros activate --build-local
```

`--no-cache` also rebuilds the two base layers, which takes much longer.

**`isaac-ros activate` exits 0 even when the build fails. Read the output.**

## Building the robots' image

### Pulling from GitHub Container Registry

The [robot registry](../../docs/CI.md#robot-registry) covers publication, tags and authentication. The
published `main` image is `ghcr.io/thornbots/isaac-ros:main-arm64-jetpack`.

Robots pull a tested nightly image now and then while online, then build their checkout as an offline
overlay. The build refuses while the stack is running.

```sh
src/isaac_ros_common/scripts/pull_robot_image.sh   # or with a tag: sha-<workspace-SHA>-arm64-jetpack
src/isaac_ros_common/scripts/build_robot_overlay.sh --check
sudo systemctl stop thornbots
src/isaac_ros_common/scripts/build_robot_overlay.sh
```

The image supplies the system, CUDA/TensorRT, librealsense, compilers and dependencies. The overlay holds
all eight packages, built together so none uses another's old messages. Models, maps and logs stay on
the host. `isaac-ros activate` uses neither the pinned image nor the overlay; only the
[startup service](../../isaac-ros-startup/README.md) does.

State files in the workspace, outside Git:

| File | Meaning |
| --- | --- |
| `.robot-image` | Pinned image ID. A failed pull or check keeps the old one. |
| `.robot-overlay-image` | Image the finished overlay was built on. Startup needs it to match `.robot-image`. Removed when a build starts, written only on success. |
| `.robot-overlay-build-image` | Image the build cache belongs to. Says nothing about readiness. |
| `.robot-overlay.lock` | A build is running. Remove a stale one only after checking that none is. |

- **Compatibility.** The check compares `docker/` (except Markdown) and the eight `package.xml` files
  byte for byte with the image. On a mismatch, pull a matching tag or publish a new image. It cannot see
  a change to the CLI's own base layers: after changing the CLI release or base configuration, pull a
  newly published image.
- **Engines.** After a base update that changes TensorRT or CUDA, regenerate the cached engine from the
  ONNX. colcon does not.
- **Old images.** Each pull is also tagged `thornbots-robot-base:<image-ID>` so pruning keeps it. Remove
  such a tag only when no workspace pins it.
- **Location.** Do not move the workspace or reuse `build/` and `install/` from another checkout: the
  symlink install holds absolute paths. Changing the pinned image clears them.
- **Offline.** The check and build never pull or install anything. Set `ISAAC_AGENT_GPU=none` on a build
  host without a GPU.
- **Fallback.** The image's own `/workspaces/ros2_ws` is a tested baseline, used only when startup is
  told to.

### Host mounts on a robot

The boot service lists its mounts in `thornbots-start.sh`: from the home directory, only the workspace and
logs. `isaac-ros activate` also reads `/etc/isaac-ros-cli/.isaac_ros_dev-dockerargs`, whose stock version
mounts `~/.ssh`, `~/.aws`, `~/.cache`, `~/.config`, `~/.gitconfig` and `~/.bash_history`.
`jetson_setup.sh` empties it on every Jetson it sets up, `ts-nano-dev` included, and keeps the original as
`.isaac_ros_dev-dockerargs.stock`. Git over SSH and host caches then do not work in that Jetson's CLI
container, so run Git on the host. On a robot set up earlier, or to undo it:

```sh
cd /etc/isaac-ros-cli
# Empty it (then exit and re-activate any running CLI container):
[ ! -s .isaac_ros_dev-dockerargs ] ||
    sudo mv .isaac_ros_dev-dockerargs .isaac_ros_dev-dockerargs.stock
sudo install -m 644 /dev/null .isaac_ros_dev-dockerargs
# Undo, until jetson_setup.sh runs again:
sudo mv .isaac_ros_dev-dockerargs.stock .isaac_ros_dev-dockerargs
```

To mount one path for one user, put its `-v` line in `~/.isaac_ros_dev-dockerargs`. The CLI always mounts
`~/.Xauthority`, shell startup files, `/tmp` and, when `SSH_AUTH_SOCK` is set, the SSH agent socket; to
withhold the agent, run `env -u SSH_AUTH_SOCK isaac-ros activate`. These containers are `--privileged`,
so a short mount list limits accidents, not a hostile process.

### Emergency local image build and shipping

Only for when no compatible registry image is available.

**On a robot:** use wall power and run `src/isaac_ros_common/scripts/build_robot_image.sh` with no host
arguments. The first run installs the CLI, which needs `uv` on `PATH`
(`curl -LsSf https://astral.sh/uv/install.sh | sh`). After a power cut, run it again; finished steps are
kept.

**On an Apple Silicon Mac**, with colima running (arm64, so no QEMU; no GPU needed):

```sh
src/isaac_ros_common/scripts/build_robot_image.sh ts-nano-sentry ts-nano-hero
```

**On the x86 laptop** (`archlinux`), under QEMU. Shipping from it is untested. `SEED_FROM` copies missing
base layers (about 21 GB) from the Mac mini, so librealsense never builds under QEMU:

```sh
sudo pacman -S qemu-user-static qemu-user-static-binfmt   # once
SEED_FROM=blaises-mini src/isaac_ros_common/scripts/build_robot_image.sh ts-nano-sentry
```

The script pins the platform to `arm64-jetpack`, so its tag is the one `activate` computes on a robot. It
ships through a local registry (`thornbots-registry`, port 5055) that each robot pulls from over
`ssh -R`, so only missing layers are sent. Then run `isaac-ros activate` on the robot without
`--build-local`.

Build from the commit the robots run: the tag ignores package sources, so an old tree ships under the
right name. `DRY_RUN=1` prints the tags without building.

## Build context is `src/`, not `docker/`

`scripts/.build_image_layers.yaml` sets the context to `src/`, so every `COPY` path in
`Dockerfile.thornbots` is relative to it, and `src/.dockerignore` decides what is left out. Packages are
copied from the checked-out submodules, **uncommitted edits included**; a clone at an old gitlink builds
old code.

By hand (the base is the CLI's realsense layer):

```bash
cd ~/workspaces/isaac_ros-jazzy/src
docker build -f isaac_ros_common/docker/Dockerfile.thornbots \
    --build-arg BASE_IMAGE=<realsense image> -t thornbots:latest .
```

## Layers

| Layer | Reruns when |
| --- | --- |
| apt: build tools and `ros-jazzy-isaac-ros-*` | the Dockerfile changes |
| `package.xml` files, then `rosdep install` | a `package.xml` changes |
| Fast DDS upgrade | `FASTDDS_REFRESH` or an earlier layer changes |
| every package, then one `colcon build` | any source changes |
| `docker/`, then its config files installed | anything in `docker/` changes |

Touching one package rebuilds all eight. While working on one, run `colcon build` in the container.

## rosdep and `--skip-keys`

The CLI's `realsense` layer builds `realsense2_camera` against its own librealsense. The Dockerfile's
rosdep step skips `realsense2_camera`, `realsense2_camera_msgs` and `librealsense2`, because apt's
versions could replace those builds.

## Shell discovery

Interactive shells get `ROS_DOMAIN_ID` (the container's, else the build arg), `rmw_fastrtps_cpp`, the
Jazzy and `ros2_ws` setup files, and a DDS profile from `dds_env.sh`. A shell must share the stack's
`ROS_DOMAIN_ID`; the profile then finds all its nodes:

| Shell | Profile |
| --- | --- |
| `THORNBOTS_REMOTE_DDS=true` | `/etc/fastdds/profile.xml` (Tailscale peers) |
| Same user as the stack | `fastdds_shell.xml`: shared memory and loopback UDP |
| Any other user | `fastdds_shell_udp.xml`: loopback UDP only |

The stack's user is `admin` where it exists, else root; `THORNBOTS_STACK_USER` overrides it.

- `ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST` is not enough: it announces only to participant ids 0-31, so
  nodes past id 31 never find each other.
- Fast DDS creates its `/dev/shm` files mode 0644. Between two users, topic names arrive but node names
  do not: `ros2 node list` is empty while `ros2 topic list` is complete.
- `ros2 node list --no-daemon` needs time on a big stack: add `--spin-time 10`.

Check both cases in your own container, as root:

```bash
scripts/dexec.sh -r -- bash src/isaac_ros_common/tests/check_shell_discovery.sh
```

## Remote DDS payload limit

With the optional Tailscale DDS profile, keep messages at or below **8,000 bytes**. Larger ones are split
into many IP fragments, and losing one loses the datagram. Nothing enforces the limit, and it does not
guarantee delivery or latency. Keep bulk topics local, send small summaries over DDS, and use a separate
bulk transfer when every byte matters. Best-effort avoids repair traffic but is no more dependable. See
the [measurements](investigations/2026-12-27-remote-dds.md).

## `sim` is not in the image

Robots never run Gazebo. A fresh container needs this once before its first sim launch:

```bash
sudo isaac_ros_common/docker/scripts/install-sim.sh
```

## Directory name vs. ROS package name

| directory in `src/` | ROS package |
|---|---|
| `ros2_dji_serial_bridge` | `dji_serial_bridge` |
| `Realsense_ROI_Depth_Rectifier` | `roi_depth_query` |
| `realsense-yolov8-nitros-bridge` | `realsense_yolov8_nitros_bridge` |
| `nav_pkg` | `thornbots_nav` |

The other four match: `sllidar_ros2`, `rf2o_laser_odometry`, `sentry_localization`, `thornbots_pkg`.

# `Dockerfile.mac`

An arm64 image for Apple Silicon Macs, without Isaac ROS, CUDA or YOLO. It runs `sim`, localization and
the aiming and estimation benches. It holds dependencies only: mount the workspace and build inside. It
has no display, so gz renders on the CPU and you watch in Foxglove.

On the Mac, with Homebrew:

```sh
brew install colima docker docker-buildx
colima start --vm-type vz --cpu 10 --memory 24 --disk 120
# add "cliPluginsExtraDirs": ["/opt/homebrew/lib/docker/cli-plugins"] to ~/.docker/config.json
cd <workspace>/src
docker buildx build --load -t thornbots-mac -f isaac_ros_common/docker/Dockerfile.mac .
docker run -d --name isaac_ros_jazzy_container --restart unless-stopped --shm-size=2g \
    -v <workspace>:/workspaces/isaac_ros-dev thornbots-mac
```

The workspace is the directory holding `src/`: mount the git checkout, not a copy. `dexec.sh` finds the
container by that name. It is the user's long-lived one; agents use `scripts/agent_container.sh`
([skill](../../.claude/skills/isaac-ros-docker/SKILL.md#your-own-container)). Then:

```sh
docker exec -it isaac_ros_jazzy_container bash
colcon build --symlink-install --packages-up-to sim   # leaves out what needs Isaac ROS
source install/setup.bash
ros2 launch sim localization_tests.launch.py foxglove:=true
```

Colima's forwarded docker socket can drop, and `docker` on the Mac then stops answering. The keepalive
supervises it, shares Foxglove (port 8765) on the Mac's tailscale IP, and restarts the container or
colima when they stop:

```sh
isaac_ros_common/scripts/mac-keepalive.sh   # (re)creates tmux session keepalive
tmux attach -t keepalive                    # windows docker, foxglove, watch
```

# Windows (WSL2)

Untested end to end. Needs an x86_64 machine with an NVIDIA GPU.

## Windows side

In an admin PowerShell, then reboot and open **Ubuntu 24.04** from the
Start menu once to create your Linux user:

```powershell
wsl --install -d Ubuntu-24.04
winget install -e --id Docker.DockerDesktop
nvidia-smi          # the GPU and a current NVIDIA Windows driver
```

Install only the Windows NVIDIA driver; never a Linux driver inside WSL.

Create `.wslconfig`, WSL2's VM settings, in your Windows home folder:

```powershell
notepad "$env:USERPROFILE\.wslconfig"
```

Paste this and save:

```ini
[wsl2]
# image builds; the default is half of RAM
memory=24GB
# WSL shares Windows' interfaces, tailscale included
networkingMode=mirrored
```

Check the name (File Explorer can save it as `.wslconfig.txt`, which WSL
ignores), then restart WSL to apply it:

```powershell
dir "$env:USERPROFILE\.wslconfig"
wsl --shutdown
```

In Docker Desktop settings:

- General: **Use the WSL 2 based engine**.
- Resources > WSL integration: enable **Ubuntu-24.04**.
- Resources > Network: **Enable host networking**. The CLI starts the
  container with `--network host`, which DDS needs.

## Ubuntu (WSL) side

From here on, use the Ubuntu shell. Check that `docker` and the GPU reach it:

```bash
nvidia-smi
docker run --rm --gpus all ubuntu nvidia-smi
```

Clone on WSL's own filesystem, never under `/mnt/c` or with Git for
Windows: CRLF breaks the scripts, `setup_workspace.sh` needs symlinks, and
`/mnt/c` bind mounts are slow.

```bash
sudo apt-get update && sudo apt-get install -y git curl usbutils
mkdir -p ~/workspaces/isaac_ros-jazzy && cd ~/workspaces/isaac_ros-jazzy
git clone --recurse-submodules https://github.com/Thornbots/thornbots_workspace.git src
```

Install the CLI ([`install_isaac_ros_cli.sh`](../scripts/install_isaac_ros_cli.sh)
needs `uv`), link our config, and build and start the image:

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
source ~/.local/bin/env
src/isaac_ros_common/scripts/install_isaac_ros_cli.sh
src/isaac_ros_common/scripts/setup_workspace.sh
echo 'export ISAAC_ROS_WS=~/workspaces/isaac_ros-jazzy' >> ~/.bashrc
source ~/.bashrc
touch ~/.Xauthority     # the CLI bind-mounts it; if missing, Docker makes a directory
isaac-ros activate --build-local
```

The first build compiles librealsense, so it is slow. Later, `isaac-ros activate` starts the container,
or opens another shell in a running one. See [Building](#building) for rebuilding after package edits.

WSLg supplies `DISPLAY` for rviz and gz. If they fail to open, launch with
`foxglove:=true` and watch in Foxglove on `ws://localhost:8765`.

## USB devices

RealSense, rplidar and the MCB reach WSL through
[usbipd-win](https://learn.microsoft.com/en-us/windows/wsl/connect-usb).
In an admin PowerShell, after each replug:

```powershell
winget install usbipd      # once
usbipd list                # find the BUSID
usbipd bind --busid 2-3    # once per device
usbipd attach --wsl --busid 2-3
```

Then `lsusb` in WSL lists it. RealSense streaming over usbip is unreliable;
use a Linux host for camera work.
