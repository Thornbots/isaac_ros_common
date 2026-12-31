# shellcheck shell=bash
# Sourced by /etc/bash.bashrc and dexec.sh. See docker/README.md, "Shell discovery".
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
