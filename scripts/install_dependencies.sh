#!/bin/bash
# BeforeInstall: install Nginx without removing the live web root.
set -euo pipefail

if ! command -v dnf >/dev/null 2>&1; then
  echo "ERROR: dnf is not available. This hook supports Amazon Linux 2023." >&2
  exit 1
fi

echo "Installing nginx, curl, and python3 if they are not already present."
dnf install -y nginx curl python3

if ! id nginx >/dev/null 2>&1; then
  echo "ERROR: the nginx package did not create the nginx user." >&2
  exit 1
fi

# The new revision is already in the deployment archive. Clear only the staging
# directory so a previous revision cannot mix with the files copied next.
rm -rf /opt/siddesha-pip/incoming
install -d -o root -g root -m 755 /opt/siddesha-pip
install -d -o root -g root -m 755 /opt/siddesha-pip/incoming
install -d -o root -g root -m 755 /usr/share/nginx/html
systemctl enable nginx
echo "Dependencies are present. The live web root was not deleted."
