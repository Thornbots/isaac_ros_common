# Isaac ROS Common

Essential utilities, packages, scripts, and testing infrastructure for Isaac ROS packages.

## Thornbots fork

This fork adds the Thornbots image and host setup on top of NVIDIA
`release-4.6`; everything below this section is upstream.

- Clone the workspace: [submodules](../README.md#working-with-submodules).
- Isaac ROS image: [`Dockerfile.thornbots`](docker/README.md#dockerfilethornbots);
  [build it locally](docker/README.md#building) or, on robots,
  [pull it from GHCR](docker/README.md#pulling-from-github-container-registry).
- Apple Silicon: [`Dockerfile.mac` container](docker/README.md#dockerfilemac)
  or [native RoboStack](macos/README.md).
- Windows with an NVIDIA GPU: [Docker Desktop on WSL2](docker/README.md#windows-wsl2).

### Agent container ownership

`scripts/agent_container.sh` makes one task's own container; commands are in the
[Docker skill](../.claude/skills/isaac-ros-docker/SKILL.md#your-own-container).

- It labels what it creates with a random ID and removes only what carries it: `run` on exit, `up`
  only on failure. After a successful `up`, remove the container with `down`.
- It refuses a task name whose container or build, install or log volumes already exist. Use `down`,
  or `clean` for stale ones, only on resources you own.
- The robot image runs through its entrypoint as `admin`; any other image runs as root, so files it
  writes to host mounts belong to root. The public amd64
  [`ros-ci` image](../docs/CI.md#warm-portable-ros-ci) is enough to build and test `sim` on x86_64.
- Set `ISAAC_AGENT_GPU=none` when Docker has no NVIDIA runtime.

### Safe launch stopping

`kill_launch.sh -l` lists the ROS `launch`/`run` roots in the container `ISAAC_ROS_CONTAINER` names, as
for `dexec.sh`. Stop one with `kill_launch.sh <pid>`, or by command text with
`kill_launch.sh --match <substring>`. PID 1, non-ROS commands and foreign processes are refused, with
no force option.

- The robot and `isaac-ros activate` run with `--pid=host`, so a visible PID may belong to the host or
  another container. The helper requires the same mount namespace and cgroup as its own.
- It sends SIGINT to each descendant through a pidfd, never to a process group, which could hold
  foreign processes. Without pidfd support in Python and the kernel it refuses to run.
- Children started after its snapshot are left to ROS launch's own shutdown.

Test with `bash tests/test_kill_launch.sh` on a Mac with Colima and the `thornbots-mac` image. It uses
its own agent containers.

## Overview

The Isaac ROS Common
repository contains an array of essential packages for building, testing, and using Isaac ROS.

<div align="center"><a class="reference internal image-reference" href="https://media.githubusercontent.com/media/NVIDIA-ISAAC-ROS/.github/release-4.6/resources/isaac_ros_docs/repositories_and_packages/isaac_ros_common/isaac_ros_common_tools.png/"><img alt="Isaac ROS DevOps tools" src="https://media.githubusercontent.com/media/NVIDIA-ISAAC-ROS/.github/release-4.6/resources/isaac_ros_docs/repositories_and_packages/isaac_ros_common/isaac_ros_common_tools.png/" width="auto"/></a></div>

For solutions to known issues, see the [Troubleshooting](https://nvidia-isaac-ros.github.io/troubleshooting/index.html) section.

---

## Documentation

Please visit the [Isaac ROS Documentation](https://nvidia-isaac-ros.github.io/repositories_and_packages/isaac_ros_common/index.html) to learn how to use this repository.

---

## Latest

Update 2026-08-18: Compatibility and integration updates for the Isaac ROS 4.6.0 release
