# isaac_ros_common

Follow [workspace rules](../AGENTS.md) and [CI](../docs/CI.md). Our additions sit on NVIDIA
`release-4.6`; leave its text alone and do not build its interface/test packages.

- Read the [Docker design](docker/README.md), [Mac setup](macos/README.md) and, for host commands, the
  [Docker skill](../.claude/skills/isaac-ros-docker/SKILL.md).
- Robots pull a registry image and build an offline overlay. Local image builds are for emergencies.
- This repo owns image layout, entry, DDS profiles and domain selection. Behaviour belongs in its own
  package and apt dependencies in `package.xml`, not a Docker layer.
- `scripts/` edits are live; `docker/` edits need a new image, on robots too.
- The CLI mounts the host's `.bashrc` and `.profile`: check them for old Humble setup before a host's
  first Jazzy run. A mount is never permission to read credentials.
