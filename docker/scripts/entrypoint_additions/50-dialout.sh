#!/bin/bash
# Sourced as root by workspace-entrypoint.sh. dialout: the MCB UART and the lidar.
groupadd -f dialout >/dev/null
adduser "${USERNAME}" dialout >/dev/null
