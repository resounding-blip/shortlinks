#!/bin/bash
# Runs once, as root, at the instance's first boot. Never add set -x: it would
# print the password to the console output.
set -euo pipefail

# Docker and git from Amazon Linux; Compose and buildx, pinned, from GitHub,
# because Amazon Linux has no package for either
dnf install -y docker git
mkdir -p /usr/local/lib/docker/cli-plugins
cd /usr/local/lib/docker/cli-plugins
curl -fsSL -o docker-compose https://github.com/docker/compose/releases/download/v5.8.1/docker-compose-linux-aarch64
curl -fsSL -o docker-buildx https://github.com/docker/buildx/releases/download/v0.39.1/buildx-v0.39.1.linux-arm64
chmod +x docker-compose docker-buildx
systemctl enable --now docker

git clone --depth 1 --branch "${git_ref}" "${repo_url}" /opt/link-shortener
cd /opt/link-shortener

# The password is made here and stays in this .env, readable by root only
umask 077
echo "POSTGRES_PASSWORD=$(openssl rand -hex 16)" > .env
chmod 600 .env

docker compose up -d --build
