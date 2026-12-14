#!/bin/bash
# Install the CodeDeploy agent and Nginx on the evaluation instance.
# Cloud-init runs this as root. It does not print credentials.
set -euo pipefail

exec > >(tee /var/log/siddesha-pip-user-data.log) 2>&1
echo "Starting user-data at $(date -u +%Y-%m-%dT%H:%M:%SZ)"

dnf install -y nginx python3 wget
install -d -o root -g root -m 755 /usr/share/nginx/html

cat > /usr/share/nginx/html/index.html <<'EOF'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Awaiting deployment</title>
</head>
<body>
  <h1>Awaiting CodeDeploy</h1>
  <p>The evaluation instance is running. The pipeline has not deployed the application yet.</p>
</body>
</html>
EOF

systemctl enable nginx
systemctl restart nginx

install_dir="/tmp/codedeploy-agent-install"
rm -rf "$install_dir"
mkdir -p "$install_dir"
cd "$install_dir"
wget -O install "https://aws-codedeploy-ap-south-2.s3.ap-south-2.amazonaws.com/latestv2/install"
chmod +x ./install
./install auto
systemctl enable codedeploy-agent
systemctl restart codedeploy-agent

ready=0
attempt=0
while [[ "$attempt" -lt 12 ]]; do
  if systemctl is-active --quiet nginx && systemctl is-active --quiet codedeploy-agent; then
    ready=1
    break
  fi
  attempt=$((attempt + 1))
  sleep 5
done

if [[ "$ready" -ne 1 ]]; then
  echo "ERROR: nginx or codedeploy-agent did not become active." >&2
  systemctl status nginx --no-pager || true
  systemctl status codedeploy-agent --no-pager || true
  exit 1
fi

echo "user-data completed at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
install -d /var/lib/siddesha-pip
date -u +%Y-%m-%dT%H:%M:%SZ > /var/lib/siddesha-pip/user-data-complete
