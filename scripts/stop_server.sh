#!/bin/bash
# ApplicationStop: stop Nginx when it is installed. Safe on a repeat deployment.
set -euo pipefail

if ! systemctl cat nginx.service >/dev/null 2>&1; then
  echo "Nginx is not installed. Nothing to stop."
  exit 0
fi

if systemctl is-active --quiet nginx; then
  systemctl stop nginx
  echo "Nginx stopped."
else
  echo "Nginx is already stopped."
fi
