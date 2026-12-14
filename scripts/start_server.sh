#!/bin/bash
# ApplicationStart: enable and restart Nginx so the new files are served.
set -euo pipefail

if ! nginx -t; then
  echo "ERROR: nginx configuration test failed." >&2
  exit 1
fi

systemctl enable nginx
systemctl restart nginx

if ! systemctl is-active --quiet nginx; then
  echo "ERROR: nginx is not active after restart." >&2
  systemctl status nginx --no-pager || true
  journalctl -u nginx -n 40 --no-pager || true
  exit 1
fi

echo "Nginx is active."
