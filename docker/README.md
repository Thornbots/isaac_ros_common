# `Dockerfile.thornbots`

The Thornbots top layer over Isaac ROS 4.6 on ROS 2 Jazzy. `isaac-ros-cli`
builds the chain `isaac_ros` -> `realsense` -> `thornbots`: the first two
Dockerfiles ship with the CLI, this one is ours. It installs the Isaac ROS apt
packages we use, builds our eight packages into `/workspaces/ros2_ws`, and
drops in the 60 fps RealSense profiles, the DDS profile and the rplidar udev
rule.

## Building

On the host, once per clone, then build and start:

```bash
src/isaac_ros_common/scripts/setup_workspace.sh
export ISAAC_ROS_WS=~/workspaces/isaac_ros-jazzy   # the workspace holding this src/
isaac-ros activate --build-local
```

`setup_workspace.sh` links `scripts/`, `.isaac-ros-cli/` and
`scripts/.build_image_layers.yaml` to where the CLI reads them; its header
lists the three paths. Without it the CLI finds none of our config and starts
a stock image.

The image tag is `nvcr.io/nvidia/isaac/ros:isaac_ros-realsense-thornbots_<hash>-<platform>`,
where `<hash>` covers the three Dockerfiles and the apt build args, **not the
package sources**. So after a package edit, `activate` finds the old image and
starts it. To bake the edit in, remove that tag and build again; BuildKit's
cache reruns only the layers whose inputs changed:

```bash
docker rmi nvcr.io/nvidia/isaac/ros:isaac_ros-realsense-thornbots_<hash>-amd64
isaac-ros activate --build-local
```

`--no-cache` also rebuilds the `isaac_ros` and `realsense` layers from
scratch, which takes much longer.

`isaac-ros activate` exits 0 even when the build fails. Read the output.

## Building the robots' image

### Pulling from GitHub Container Registry

See the [robot registry](../../docs/CI.md#robot-registry) for nightly and
release publication, test gates, tags and authentication. For the published
`main` image:

```sh
docker pull ghcr.io/thornbots/isaac-ros:main-arm64-jetpack
```

Robots normally pull a tested nightly image occasionally while online, then
build their current checkout as an offline overlay:

```sh
src/isaac_ros_common/scripts/pull_robot_image.sh
# Optional exact registry tag instead of nightly-arm64-jetpack:
# src/isaac_ros_common/scripts/pull_robot_image.sh sha-<workspace-SHA>-arm64-jetpack
src/isaac_ros_common/scripts/build_robot_overlay.sh --check
src/isaac_ros_common/scripts/build_robot_overlay.sh
```

The pull helper resolves the tag to an immutable local Docker image ID, checks
compatibility, retains it under `thornbots-robot-base:<image-ID>` to protect
it from dangling-image pruning when nightly moves, then atomically writes
`<workspace>/.robot-image`. Remove retired local base tags explicitly only
after confirming no prepared workspace needs them. Failed pulls
or checks preserve the previous pin. The workspace is the parent of this
checkout's `src/` directory; state and artifacts are local, outside Git.
This is the robot startup interface: the helper no longer retags the CLI image
name, and `isaac-ros activate` does not consume `.robot-image` or select this
overlay. Use the robot startup service for this workflow. Developer CLI image
build/activation remains the separate workflow described above.
The pinned image retains its CI-tested baked application in
`/workspaces/ros2_ws` as the startup baseline fallback.

The image supplies Ubuntu/ROS/Isaac ROS, CUDA/TensorRT, the custom RealSense
build, compilers, all rosdep-resolved dependencies, DDS/camera/udev setup and
container entry helpers. The overlay owns all eight application packages,
including generated messages, binaries, Python modules, launch files and
package configuration. Build them together so interface changes cannot leave
a baked consumer using an older message ABI. Model assets, maps and recorded
logs stay on the host workspace/data mounts. If a base update changes
TensorRT/CUDA compatibility, regenerate the cached engine from the preserved
ONNX before relying on it; colcon does not rebuild TensorRT engines.

Compatibility compares every non-document file and symlink in the checkout's
`isaac_ros_common/docker/` (including the Dockerfile, excluding README/Markdown docs) against
`/opt/thornbots/docker`, plus all eight `package.xml` files against the image's
`/workspaces/ros2_ws/src`. This works with existing published images without
new labels or Dockerfile changes. Source and helper changes outside `docker/`
do not require another pull. A mismatch names the dependency inputs that
changed; pull a compatible tag, or publish a new image if none matches.

The upstream Isaac ROS CLI base layers are selected by the pinned
`release-4.6` CLI/configuration used for image publication. Existing images do
not carry copies of those upstream Dockerfiles or a machine-readable base
contract. A CLI release/base configuration change therefore requires pulling
a newly published image; the offline check cannot detect it. The byte check
covers the Thornbots Docker inputs and package manifests only.

Both `--check` and build run without network access or automatic image pulls.
The build uses only `/opt/ros/jazzy` as its underlay, explicitly selects all
eight robot packages, caps compilation at two colcon workers with
`MAKEFLAGS=-j2`, selects the image CUDA compiler and Orin `sm_87` architecture
explicitly, and never installs dependencies. It uses an isolated,
task-owned container, removed on exit, through `agent_container.sh`. On
build-only CI hosts without a GPU, set `ISAAC_AGENT_GPU=none`; robots retain
the default GPU runtime injection. Host
`build/`, `install/`, `log/` persist at the canonical
`/workspaces/isaac_ros-dev` paths inside the container, so symlink installs
remain valid in startup's workspace mount. Do not relocate the workspace or
reuse its artifacts from another checkout. Changing the pinned image clears
these artifacts before rebuilding.

Stop `thornbots` before rebuilding (`sudo systemctl stop thornbots`); the helper
refuses to modify artifacts mounted by an active `thornbots-runtime` container.
Before any rebuild attempt that passes this runtime guard, `.robot-overlay-image` is removed. Only a successful
build that resolves all eight packages to the overlay's install prefixes
atomically writes the image ID to `.robot-overlay-image`. Startup must require
this marker to match `.robot-image`, source only `/opt/ros/jazzy/setup.bash`
then `install/local_setup.bash`, and verify those eight prefixes. To use the
baked fallback, startup must explicitly select baseline mode. Failed builds
leave their artifacts for diagnosis but never mark them ready. The additional
`.robot-overlay-build-image` file tracks the build cache's underlay; it is not
a startup readiness marker. Concurrent builds are refused by
`.robot-overlay.lock`; remove a stale lock only after confirming no build runs.

### Host mounts on a robot

The boot service lists its mounts in `thornbots-start.sh`, none from the home
directory except the workspace and logs. `isaac-ros activate` also reads
`/etc/isaac-ros-cli/.isaac_ros_dev-dockerargs`, whose stock version mounts
`~/.ssh`, `~/.aws`, `~/.cache`, `~/.config`, `~/.gitconfig` and
`~/.bash_history`. `jetson_setup.sh` empties it on robots and keeps the
original as `.isaac_ros_dev-dockerargs.stock`. Only Jetsons set up with that
script change, `ts-nano-dev` included; other developer machines do not. Git
over SSH and host caches then stop working inside a Jetson's CLI container, so
run Git on the host. On a robot set up earlier, or to undo it:

```sh
cd /etc/isaac-ros-cli
# Empty it (then exit and re-activate any running CLI container):
[ ! -s .isaac_ros_dev-dockerargs ] ||
    sudo mv .isaac_ros_dev-dockerargs .isaac_ros_dev-dockerargs.stock
sudo install -m 644 /dev/null .isaac_ros_dev-dockerargs
# Undo, until jetson_setup.sh runs again:
sudo mv .isaac_ros_dev-dockerargs.stock .isaac_ros_dev-dockerargs
```

To mount one path for one user, put its `-v` line in
`~/.isaac_ros_dev-dockerargs`; the CLI adds that file's arguments to these.
The CLI always mounts `~/.Xauthority`, shell startup files, `/tmp` and, when
`SSH_AUTH_SOCK` is set, the SSH agent socket. To withhold a forwarded agent,
run `env -u SSH_AUTH_SOCK isaac-ros activate`. These containers are
`--privileged`, so a short mount list limits accidents, not a hostile process.

### Emergency local image build and shipping

Local image builds and shipping are emergency fallbacks when a compatible
registry image is unavailable. Prefer registry pulls and offline overlays for
routine robot updates. The following legacy build helpers remain available.

To build on a robot, use wall power and run
`src/isaac_ros_common/scripts/build_robot_image.sh` on it with no host
arguments (29 min on `ts-nano-dev` with the `isaac_ros` and `realsense`
layers cached; see [T29 hardware acceptance](../../docs/ROBOT_TESTS.md#robot-image-workflow)). The first run installs the CLI,
which needs `uv`; the robots don't ship it
(`curl -LsSf https://astral.sh/uv/install.sh | sh`, `~/.local/bin` on
`PATH`). A power cut loses only the step it lands in: BuildKit keeps every
finished step, and a rerun after one during the export was all `CACHED`
(the sentry, 2026-10-04). Building on an Apple Silicon Mac
and shipping it is a stopgap. The Orins and the Mac's colima VM are both
arm64, so it builds natively with no QEMU, and nothing in the build needs a
GPU. On the Mac, with colima running:

```sh
src/isaac_ros_common/scripts/build_robot_image.sh ts-nano-sentry ts-nano-hero
```

It installs the CLI if missing (`install_isaac_ros_cli.sh`), then builds
through the CLI's own `build_image_layers.py`. The platform is pinned to
`arm64-jetpack` instead of detected, so the tag matches what `activate`
computes on a robot from the same checkout: the robots' apt CLI ships the
same Dockerfiles and apt config byte for byte. Every layer builds locally
(the CLI's registry check probes names nvcr.io doesn't serve): 26 min cold,
most of it `realsense`, then BuildKit's cache makes reruns quick. It
then pushes to a `registry:2` on the Mac (`thornbots-registry`, port 5055;
AirPlay holds 5000), and each robot pulls it through `ssh -R` and retags
it. Only layers the robot lacks cross the link. A registry the script
started is stopped when it exits, keeping its volume for the next run; one
already running stays up. On the robot, a plain
`isaac-ros activate` (no `--build-local`) then starts it.

Keep the Mac's checkout at the commit the robots run: the tag hashes only
the Dockerfiles, so a stale package tree ships under the right name.
`DRY_RUN=1` prints the tag and the base layers' tags without building.

When both base layers (`isaac_ros`, `realsense`) are already tagged on the
host, only `Dockerfile.thornbots` builds, on top of them (the CLI's
`leaf_only`). The CLI's own skip asks the registry, which never has them.

### On the x86 laptop

`archlinux` builds the same image under QEMU, then ships it the same way.
Once per laptop, register arm64 emulation:

```sh
sudo pacman -S qemu-user-static qemu-user-static-binfmt
```

Once per base-layer change, copy the base layers from the Mac mini
(`docker save` over ssh, about 21 GB) so librealsense never builds under
QEMU, then build and ship:

```sh
SEED_FROM=blaises-mini src/isaac_ros_common/scripts/build_robot_image.sh ts-nano-sentry
```

Later runs skip the copy. The thornbots layer took about 22 min under
QEMU on 2026-10-03, colcon 10 min of it, and its tag matched the Mac's.
Shipping from the laptop is untested.

## Build context is `src/`, not `docker/`

`scripts/.build_image_layers.yaml` sets `context_overrides: thornbots: ../..`,
relative to this directory. Every `COPY` path in `Dockerfile.thornbots` is
relative to `isaac_ros-dev/src/`, and `src/.dockerignore` keeps `.git`,
build artifacts, `sim/` and everything in `isaac_ros_common/` except
`docker/` out of the context.

Building it by hand (the base is the CLI's realsense layer):

```bash
cd ~/workspaces/isaac_ros-jazzy/src
docker build -f isaac_ros_common/docker/Dockerfile.thornbots \
    --build-arg BASE_IMAGE=<realsense image> -t thornbots:latest .
```

## Sources come from the submodules

Packages are `COPY`ed from the checked-out submodules, **uncommitted edits
included**. A teammate's clone at a stale gitlink builds the old code no
matter how current the package remote is. `git submodule update` rewinds each
submodule to the recorded SHA and detaches HEAD; `git submodule update
--remote` follows the `branch` key in `src/.gitmodules`.

## Layers

| layer | what | reruns when |
|---|---|---|
| 1 | apt: build tools and the `ros-jazzy-isaac-ros-*` packages | this file changes |
| 2 | `COPY --parents */package.xml`, then `rosdep install` | a `package.xml` changes |
| 3 | `COPY` of every package, then one `colcon build` | any source changes |
| 4 | `COPY` of `docker/`, then one `RUN` that installs the config files | anything in `docker/` changes |

`--parents` and `--exclude` need the `dockerfile:1.7-labs` syntax line at the
top. Layer 3 excludes `isaac_ros_common/` and the top-level `*.md` files, so
editing a plan doesn't rebuild the packages.

All eight packages share one `colcon build`, so touching one rebuilds all
eight. The packages move together anyway, and one invocation lets colcon order
and parallelise them. When iterating on one package, `colcon build` inside the
running container instead.

The Humble image sat at 127 of overlay2's ~128 layers on aarch64, 25 of them
from this file. On x86_64 (2026-09-26) the Jazzy image is 42: `isaac_ros` 25,
`realsense` 9, this file 8 (the seven `RUN`/`COPY` steps behind the four
rows above, plus a 4 kB `WORKDIR`). Check headroom with
`docker inspect <image> --format '{{len .RootFS.Layers}}'`.

## rosdep and `--skip-keys`

Layer 2 runs

```
rosdep install -y --from-paths $ROS_WS/src --ignore-src --rosdistro jazzy \
    --skip-keys "realsense2_camera realsense2_camera_msgs librealsense2"
```

The CLI's `Dockerfile.realsense` builds `realsense2_camera` from source with
bloom and strips the `ros-jazzy-librealsense2` dependency so it links against
the librealsense it built. Letting rosdep resolve those keys from apt could
pull the stock debs over the custom ones. The same exclusion applies to
`librealsense2`, now declared as a build dependency by the ROI package.
`--ignore-src` covers the
inter-package deps, which resolve because all eight manifests are present.

The Humble image pinned `ros-humble-diagnostic-updater >= 4.0.7` because 4.0.6
shipped no `libdiagnostic_updater.so`. Jazzy ships 4.2.x, so the pin is gone.

## Container user, udev, environment

- `dialout`: `scripts/entrypoint_additions/50-dialout.sh`, which the CLI's
  `workspace-entrypoint.sh` sources as root at container start.
- `udev_rules/98-rplidar.rules` and `scripts/hotplug-rplidar.sh` go to
  `/etc/udev/rules.d/` and `/opt/rplidar/`.
- `/etc/bash.bashrc` gets `ROS_DOMAIN_ID` (the container's, else the build arg,
  default 1 until the [domain-0 switch](../../docs/ROADMAP.md#later-needs-a-robot)),
  [`dds_env.sh`](#shell-discovery), `rmw_fastrtps_cpp`, and the Jazzy and
  `ros2_ws` setup files.

### Shell discovery

A shell attached to a running stack must share its `ROS_DOMAIN_ID`, and
`dds_env.sh` picks the profile that finds all of its nodes:

| Shell | Profile |
| --- | --- |
| `THORNBOTS_REMOTE_DDS=true` | `/etc/fastdds/profile.xml` (Tailscale peers) |
| Same user as the stack | `fastdds_shell.xml`: shared memory and loopback UDP |
| Any other user | `fastdds_shell_udp.xml`: loopback UDP only |

The stack's user is `admin` where it exists, else root; `THORNBOTS_STACK_USER`
overrides it. The two local profiles exist because (measured 2026-12-27):

- `ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST` announces only to participant ids
  0-31. A shell past id 31 never finds a `LOCALHOST` node past id 31.
- Fast DDS creates its `/dev/shm` files mode 0644. Between two users, topic
  names arrive over UDP but node names do not: `ros2 node list` is empty while
  `ros2 topic list` is complete.

`ros2 node list --no-daemon` also needs time on a big stack; pass
`--spin-time 10`. Check both cases in your own container, as root:

```bash
scripts/dexec.sh -r -- bash src/isaac_ros_common/tests/check_shell_discovery.sh
```

### Remote DDS payload limit

With the optional Tailscale DDS profile, keep application payloads at or below
**8,000 bytes per message**. The cross-site Jazzy test exercised 8,000-byte
payloads at 5 Hz per stream, alongside 32-byte payloads at 20 Hz per stream.
Across 30 trials, 60,297 of 60,300 messages arrived with their stamps intact;
the three losses were all best-effort. This is a supported operating limit,
not an enforced cap or a latency guarantee. Keep bulk topics local and send
small summaries over DDS; use a separate bulk transfer when every byte matters.
Switching a large topic to best-effort avoids reliable repairs but doesn't
make its delivery dependable.

#### Why larger messages aren't supported

The default UDP transport can put a 60 kB sample in one datagram. At a
1,280-byte IPv4 MTU, that takes about 48 IP fragments. If one is lost, IP
can't hand the datagram to DDS, so reliable repair must send it again. A
300 kB sample is already split by DDS, but its full-sized RTPS fragments
can still be fragmented by IP. Reducing `maxMessageSize` to 1,200 bytes
avoids that second layer, but can leave hundreds of UDP datagrams per
sample and doesn't pace them. The cross-site trial still tripped its
packet-rate cutoff at 1,200 bytes. An interface whitelist was also not
reliable. Multiple advertised routes can add traffic but aren't needed to
reproduce delayed or missing samples.

On the Mac mini, two isolated Jazzy containers (Fast DDS 2.14.6) shared only a
1,280-byte MTU veth pair. Both sent 60,000-byte reliable payloads at 1 Hz
and 300,000-byte payloads at 0.5 Hz for six seconds. The
[`dds_link_probe.py`](../../scripts/dds_link_probe.py) checked sequence,
stamp and body. Counts below combine both directions at the 13-to-15-second
probe deadline. The impaired cases used `netem delay 30ms loss 2%` in each
direction, with a 1 Gbit/s rate unless noted.

| Link and transport | 60 kB received | 300 kB received | Largest delivered latency |
| --- | ---: | ---: | ---: |
| Clean, default UDP | 12/12 | 6/6 | 1.5 ms |
| 30 ms delay, 2% packet loss, default UDP | 12/12 | 4/6 | 5.12 s |
| Same impairment, 1,200-byte UDP messages | 11/12 | 6/6 | 1.13 s |
| Same impairment, default UDP best-effort | 5/12 | 0/6 | 38.6 ms |
| Same loss and delay, default UDP at 2 Mbit/s | 0/12 | 0/6 | — |

Linux counted 4,814 outgoing IP fragments in the lossy default UDP trial,
but none with 1,200-byte UDP messages. The smaller datagrams still produced
906 UDP receive-buffer errors across both containers in that run.
In separate runs without a rate setting, 1,200-byte UDP alone delivered
18/18 with a 3.12 s maximum; doubling the effective receive buffer
(213 kB to 426 kB) delivered 18/18 with a 292 ms maximum. Asynchronous
1,200-byte UDP with a FIFO flow controller (6,000 bytes per 20 ms) also
delivered 18/18 but took up to 3.98 s. Those runs had no receive-buffer
errors, so the latency differences don't establish a fix. An 8 kB
reliable control also missed the deadline on the deliberately impaired
link; the supported limit does not guarantee delivery under sustained loss.

The isolated tests reproduced the loss and delay, not the full cross-site
peak packet rate. No new Mini-to-archlinux DDS run was done: the Mini's
Colima guest had no tailnet-reachable UDP locator. No profile, discovery,
or shared-memory defaults changed.

## `sim` is deliberately not in the image

Real hardware never launches gz-sim, so `sim` and its dependencies stay out.
It is the one first-party package with no `/workspaces/ros2_ws` copy, so
`src/sim` edits are live immediately. A fresh container needs this once
before its first sim launch:

```bash
sudo isaac_ros_common/docker/scripts/install-sim.sh
```

On the Isaac ROS image it skips the same [rosdep keys](#rosdep-and---skip-keys)
as the Dockerfile.

## Directory name vs. ROS package name

| directory in `src/` | ROS package |
|---|---|
| `ros2_dji_serial_bridge` | `dji_serial_bridge` |
| `Realsense_ROI_Depth_Rectifier` | `roi_depth_query` |
| `realsense-yolov8-nitros-bridge` | `realsense_yolov8_nitros_bridge` |
| `nav_pkg` | `thornbots_nav` |

The other four (`sllidar_ros2`, `rf2o_laser_odometry`, `sentry_localization`,
`thornbots_pkg`) match. `rf2o_laser_odometry` is a Thornbots fork: upstream
caches the lidar-to-base transform at startup, which breaks on our panning
head (see `sentry_localization/README.md`).

# `Dockerfile.mac`

An arm64 image for Apple Silicon Macs without Isaac ROS, CUDA or YOLO. It
runs `sim`, localization and the aiming and estimation benches. It holds
dependencies only: bind-mount the workspace and build inside the container.
It has no display: gz renders its sensors headless on Mesa llvmpipe (Docker
on macOS passes no GPU), the benches skip the gz and rviz windows, and you
watch a run in Foxglove, below.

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

The workspace is the directory holding `src/`: mount the git checkout, not
a copy, or edits never reach the container. The name matches
`.isaac-ros-cli/config.yaml`, so `dexec.sh` and friends find it. This is the
user's long-lived container; agents use `scripts/agent_container.sh` instead
([skill](../../.claude/skills/isaac-ros-docker/SKILL.md#your-own-container)).
Then:

```sh
docker exec -it isaac_ros_jazzy_container bash
colcon build --symlink-install --packages-up-to sim
source install/setup.bash
ros2 launch sim localization_tests.launch.py
```

colima forwards the VM's docker socket to the Mac over one unsupervised ssh
connection; when it drops, `docker` on the Mac just stops answering. The
keepalive replaces it with supervised ssh loops in a tmux session, and also
shares Foxglove (port 8765, which `sim.launch.py` and every test launch
serve when started with `foxglove:=true`; it is off by default) on the Mac's
tailscale IP:

```sh
isaac_ros_common/scripts/mac-keepalive.sh   # (re)creates tmux session keepalive
tmux attach -t keepalive                    # windows docker, foxglove, watch
```

`watch` restarts the container if it stopped and colima if the VM stops
answering ssh.

`--packages-up-to sim` builds `sim` and the packages its manifests depend on.
That leaves out `realsense-yolov8-nitros-bridge` (it needs Isaac ROS) and
`isaac_ros_common`'s upstream packages. `Dockerfile.mac.dockerignore` keeps
the YOLO bridge's manifest out of rosdep for the same reason.

# Windows (WSL2)

Untested end to end. Requires an x86_64 machine with an NVIDIA GPU. Docker
Desktop runs the engine on WSL2, and everything below the Windows steps runs
in an Ubuntu 24.04 WSL shell, not PowerShell.

## Windows side

In an admin PowerShell, then reboot and open **Ubuntu 24.04** from the
Start menu once to create your Linux user:

```powershell
wsl --install -d Ubuntu-24.04
winget install -e --id Docker.DockerDesktop
nvidia-smi          # the GPU and a current NVIDIA Windows driver
```

Install only the Windows NVIDIA driver; never a Linux driver inside WSL.

WSL2's VM settings, which Docker Desktop's engine shares, live in
`.wslconfig` in your Windows home folder (`C:\Users\<you>\.wslconfig`).
It doesn't exist by default. Create it from PowerShell and answer yes when
Notepad offers to create the file:

```powershell
notepad "$env:USERPROFILE\.wslconfig"
```

Paste this, save, and close Notepad:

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

This is not `/etc/wsl.conf`, which configures one distro from inside it.

In Docker Desktop settings:

- General: **Use the WSL 2 based engine**.
- Resources > WSL integration: enable **Ubuntu-24.04**.
- Resources > Network: **Enable host networking**. The CLI starts the
  container with `--network host`, which DDS needs.

## Ubuntu (WSL) side

Check that `docker` and the GPU reach the distro:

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

The first build compiles librealsense, roughly half an hour. Later, start
the container with `isaac-ros activate` (see [Building](#building) for
rebuilding after package edits). Running `isaac-ros activate` again from
another WSL shell attaches a second shell to the running container.

WSLg supplies `DISPLAY` for rviz and gz. If they fail to open, watch in
Foxglove on `ws://localhost:8765`.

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
