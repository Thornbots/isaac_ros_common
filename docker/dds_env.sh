# shellcheck shell=bash
# dds_env.sh: sourced by /etc/bash.bashrc and dexec.sh. Picks the Fast DDS
# profile that lets this shell find every node of the container's stack.
#   THORNBOTS_REMOTE_DDS true/1  -> cable profile (the robots' Tailscale peers)
#   otherwise, the stack's user  -> fastdds_shell.xml (SHM + loopback UDP)
#   otherwise, any other user    -> fastdds_shell_udp.xml (loopback UDP only)
# The stack's user is $THORNBOTS_STACK_USER, else admin where that user exists,
# else root (Dockerfile.mac). See docker/README.md, "Shell discovery".
_dds_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_dds_user="${THORNBOTS_STACK_USER:-admin}"
id -u "$_dds_user" >/dev/null 2>&1 || _dds_user=root
unset ROS_AUTOMATIC_DISCOVERY_RANGE
case "${THORNBOTS_REMOTE_DDS:-false}" in
    1|true|TRUE|True) FASTRTPS_DEFAULT_PROFILES_FILE=/etc/fastdds/profile.xml ;;
    *)  if [ "$(id -u)" = "$(id -u "$_dds_user")" ]; then
            FASTRTPS_DEFAULT_PROFILES_FILE="$_dds_dir/fastdds_shell.xml"
        else
            FASTRTPS_DEFAULT_PROFILES_FILE="$_dds_dir/fastdds_shell_udp.xml"
        fi ;;
esac
export FASTRTPS_DEFAULT_PROFILES_FILE
unset _dds_dir _dds_user
