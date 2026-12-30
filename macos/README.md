# The workspace natively on a Mac

Runs sim, the benches and their gz and rviz windows on an Apple Silicon Mac, from
[RoboStack](https://robostack.github.io/)'s Jazzy packages. Like
[`Dockerfile.mac`](../docker/README.md#dockerfilemac) it has no Isaac ROS, CUDA or YOLO.

## Set up

With [pixi](https://pixi.sh) (`brew install pixi`), from this directory:

```bash
pixi install      # the ROS environment, into .pixi/
pixi run build    # sim, thornbots_pkg, sentry_localization and what they need, except sllidar_ros2
```

This builds into `build/` and `install/` here, not the workspace's.

## Run

```bash
pixi shell
source install/setup.bash
ros2 launch sim estimation.launch.py
ros2 launch sim shot_hit.launch.py
ros2 launch sim localization_tests.launch.py
```

`headless:=true` drops the windows; `foxglove:=true` serves Foxglove on port 8765.

Stop a launch with Ctrl-C: macOS has no `PR_SET_PDEATHSIG`, so `kill -9` leaves nodes running.

## Constraints

- `LDFLAGS=-Wl,-dead_strip_dylibs` (`pixi.toml`): without it C++ nodes link the message packages'
  Python bindings and abort at load.
- `FASTDDS_BUILTIN_TRANSPORTS=UDPv4` (`pixi.toml`): Fast DDS shared memory makes the benches many times
  slower on macOS.
- `python/sitecustomize.py`: SIP strips `DYLD_LIBRARY_PATH` from Python nodes, which then cannot load
  our message libraries, so it rebuilds the path and re-execs once.
