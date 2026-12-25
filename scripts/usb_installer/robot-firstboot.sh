#!/bin/bash
# robot-firstboot.sh: robot-firstboot.service, until setup is done. Stage 1
# (first boot): tailscale, clone the workspace, robot_setup.sh (reboots).
# Stage 2 (next boot): pull the registry image, build the overlay, and once a
# model file is present start thornbots.service and disable this unit. Until
# then it fails and says what to run. Log: journalctl -u robot-firstboot; state
# in /var/lib/robot-firstboot. Re-runs a failed stage on the next boot.
set +x
set -euo pipefail
S=/var/lib/robot-firstboot
# shellcheck source=/dev/null
source "$S/robot.env"
H=$(getent passwd "$ROBOT_USER" | cut -d: -f6)
WS="$H/workspaces/isaac_ros-dev"
as_user() { sudo -u "$ROBOT_USER" -H "$@"; }

tailscale_state() {
    local status state
    for _ in $(seq 30); do
        status=$(timeout 5 tailscale status --json 2>/dev/null || true)
        state=$(python3 -c 'import json, sys
try:
    print(json.load(sys.stdin).get("BackendState", ""))
except (ValueError, AttributeError):
    pass' <<< "$status")
        case "$state" in
            Running|NeedsLogin) printf '%s\n' "$state"; return 0 ;;
            ""|NoState|Starting) sleep 2 ;;
            *) break ;;
        esac
    done
    echo "Tailscale is not ready; retry firstboot after checking network and tailscaled." >&2
    return 1
}

for _ in $(seq 60); do curl -fsI https://github.com >/dev/null 2>&1 && break; sleep 5; done

if [ ! -e "$S/stage1-done" ]; then
    command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
    if [ -n "${TS_AUTHKEY:-}" ]; then
        state=$(tailscale_state)
        if [ "$state" = NeedsLogin ]; then
            # An OAuth client secret needs the flags an auth key carries itself.
            key="$TS_AUTHKEY"; [[ "$key" == tskey-client-* ]] && key+="?ephemeral=false&preauthorized=true"
            # up can echo its authkey in a suggested command on preference errors.
            if ! timeout 120 tailscale up --ssh --hostname "$ROBOT_HOSTNAME" \
                --advertise-tags=tag:jetsons --accept-dns=false --authkey "$key" >/dev/null 2>&1; then
                echo "Tailscale authentication failed; check network and saved preferences, then retry firstboot." >&2
                exit 1
            fi
            state=$(tailscale_state)
            if [ "$state" != Running ]; then
                echo "Tailscale still needs login; retry firstboot after checking authentication." >&2
                exit 1
            fi
        fi
    fi
    command -v git >/dev/null || apt-get install -y -q git
    # src appears only once clone, submodules and branches all succeeded, so an
    # interrupted attempt starts over and a finished one is never touched again.
    if [ ! -d "$WS/src/.git" ]; then
        as_user mkdir -p "$WS"
        as_user rm -rf "$WS/src.partial"
        as_user git clone -q --recurse-submodules "$WS_REPO" "$WS/src.partial"
        as_user git -C "$WS/src.partial" submodule foreach -q \
            'git checkout -q $(git config -f $toplevel/.gitmodules submodule.$name.branch)'
        [ ! -e "$WS/src" ] || as_user rmdir "$WS/src"
        as_user mv "$WS/src.partial" "$WS/src"
    fi
    as_user "$WS/src/isaac_ros_common/scripts/setup_workspace.sh"
    # Setup records completion before its final power-mode change can reboot.
    SUDO_USER="$ROBOT_USER" ROBOT_SETUP_COMPLETE_FILE="$S/stage1-done" \
        bash "$WS/src/isaac_ros_common/scripts/robot_setup.sh"
    exit 0
fi

fail() {
    printf '%s\n' "ERROR: $1" "${@:2}" "Then run: sudo systemctl start robot-firstboot" >&2
    exit 1
}
# What thornbots-start.sh requires before it starts the overlay.
overlay_ready() {
    [ -f "$WS/install/local_setup.bash" ] && [ -s "$WS/.robot-image" ] &&
        cmp -s "$WS/.robot-image" "$WS/.robot-overlay-image"
}
helpers="$WS/src/isaac_ros_common/scripts"

if [ ! -e "$S/image-done" ]; then
    if ! overlay_ready; then
        boot_id=$(cat /proc/sys/kernel/random/boot_id)
        # A power cut mid-build leaves a lock and a stopped container that block retries.
        if [ -e "$S/overlay-boot" ] && [ "$(cat "$S/overlay-boot")" != "$boot_id" ]; then
            for c in $(docker ps -aq --filter "label=thornbots.artifacts=$WS" \
                       --filter status=exited --filter status=created); do
                docker rm -f -v "$c"
            done
            [ ! -d "$WS/.robot-overlay.lock" ] || rmdir "$WS/.robot-overlay.lock"
        fi
        echo "$boot_id" > "$S/overlay-boot"
        # The registry publishes one image per workspace branch.
        branch=$(as_user git -C "$WS/src" rev-parse --abbrev-ref HEAD)
        tag="${branch//\//-}-arm64-jetpack"
        if ! { as_user "$helpers/pull_robot_image.sh" "$tag" &&
               as_user "$helpers/build_robot_overlay.sh"; }; then
            fail "the robot image and overlay are not ready, so the stack cannot start." \
                "Fix the error above, then on this robot as $ROBOT_USER run:" \
                "  $helpers/pull_robot_image.sh $tag" \
                "  $helpers/build_robot_overlay.sh"
        fi
    fi
    touch "$S/image-done"
fi

launch_env=/etc/thornbots/launch.env
[ -f "$launch_env" ] || fail "$launch_env is missing. Run:" \
    "  sudo bash $WS/src/isaac-ros-startup/install.sh --ws $WS"
# shellcheck source=/dev/null
read -r engine onnx <<< "$(source "$launch_env"; echo "${ENGINE_REL_PATH:-unset} ${ONNX_REL_PATH:-unset}")"
[ -s "$WS/$engine" ] || [ -s "$WS/$onnx" ] ||
    fail "no detection model, so the stack cannot start. First boot does not provide one." \
        "Copy the ONNX to $WS/$onnx" "(or a built engine to $WS/$engine)."
systemctl disable robot-firstboot.service
systemctl start thornbots.service
