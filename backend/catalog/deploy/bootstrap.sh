#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y python3-venv python3-pip caddy rsync
id dressed >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/dressed dressed
install -d -o dressed -g dressed -m 750 /opt/dressed /var/lib/dressed/media /etc/dressed
python3 -m venv /opt/dressed/venv
chown -R root:root /opt/dressed
chmod -R a+rX /opt/dressed
# The application, password hashes and provider key are installed separately.
