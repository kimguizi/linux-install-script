#!/usr/bin/env bash
set -Eeuo pipefail

# ===== 可按需修改 =====
TIMEZONE="Asia/Shanghai"
DNS1="1.1.1.1"
DNS2="8.8.8.8"

log() {
  echo -e "\033[32m[INFO]\033[0m $*"
}

warn() {
  echo -e "\033[33m[WARN]\033[0m $*"
}

die() {
  echo -e "\033[31m[ERROR]\033[0m $*" >&2
  exit 1
}

trap 'echo -e "\033[31m[ERROR]\033[0m 脚本执行失败，出错行: ${BASH_LINENO[0]}" >&2' ERR

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    die "请使用 root 或 sudo 运行此脚本"
  fi
}

detect_os() {
  [ -f /etc/os-release ] || die "无法识别系统"
  . /etc/os-release

  OS_ID="${ID:-}"
  OS_VERSION_ID="${VERSION_ID:-}"
  OS_CODENAME="${VERSION_CODENAME:-}"

  if command -v apt-get >/dev/null 2>&1; then
    PKG_MANAGER="apt"
    if [ -z "${OS_CODENAME}" ] && command -v lsb_release >/dev/null 2>&1; then
      OS_CODENAME="$(lsb_release -cs)"
    fi
  elif command -v dnf >/dev/null 2>&1; then
    PKG_MANAGER="dnf"
  elif command -v yum >/dev/null 2>&1; then
    PKG_MANAGER="yum"
  else
    die "不支持的包管理器"
  fi

  log "检测到系统: ${OS_ID} ${OS_VERSION_ID}"
  log "包管理器: ${PKG_MANAGER}"
}

set_dns() {
  log "配置 DNS"

  if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
    mkdir -p /etc/systemd/resolved.conf.d
    cat >/etc/systemd/resolved.conf.d/99-custom-dns.conf <<EOF
[Resolve]
DNS=${DNS1} ${DNS2}
FallbackDNS=${DNS1} ${DNS2}
EOF
    systemctl restart systemd-resolved
    log "已写入 systemd-resolved 配置"
  fi

  if [ -L /etc/resolv.conf ]; then
    warn "/etc/resolv.conf 是符号链接，已优先使用 systemd-resolved 配置"
  else
    [ -f /etc/resolv.conf ] && cp /etc/resolv.conf /etc/resolv.conf.bak || true
    cat >/etc/resolv.conf <<EOF
nameserver ${DNS1}
nameserver ${DNS2}
EOF
    log "已写入 /etc/resolv.conf"
  fi
}

sync_time_apt() {
  log "安装并启用时间同步"
  apt-get update -y
  apt-get install -y chrony ca-certificates curl gnupg lsb-release apt-transport-https software-properties-common
  timedatectl set-timezone "${TIMEZONE}" || true
  timedatectl set-ntp true || true
  systemctl enable --now chrony
}

sync_time_rpm() {
  log "安装并启用时间同步"
  if [ "${PKG_MANAGER}" = "dnf" ]; then
    dnf install -y chrony ca-certificates curl gnupg2
  else
    yum install -y chrony ca-certificates curl gnupg2
  fi
  timedatectl set-timezone "${TIMEZONE}" || true
  timedatectl set-ntp true || true
  systemctl enable --now chronyd
}

install_docker_apt() {
  log "卸载旧版 Docker（如有）"
  apt-get remove -y docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc || true

  log "添加 Docker 官方 GPG key"
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${OS_ID}/gpg" | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg

  [ -n "${OS_CODENAME}" ] || die "无法识别系统代号 VERSION_CODENAME"

  log "添加 Docker 官方仓库"
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${OS_ID} ${OS_CODENAME} stable" \
    >/etc/apt/sources.list.d/docker.list

  apt-get update -y

  log "安装 Docker"
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

  systemctl enable --now docker
}

install_docker_rpm() {
  log "卸载旧版 Docker（如有）"
  if [ "${PKG_MANAGER}" = "dnf" ]; then
    dnf remove -y docker docker-client docker-client-latest docker-common docker-latest docker-latest-logrotate docker-logrotate docker-engine || true
    dnf install -y dnf-plugins-core
    dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    dnf install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  else
    yum remove -y docker docker-client docker-client-latest docker-common docker-latest docker-latest-logrotate docker-logrotate docker-engine || true
    yum install -y yum-utils
    yum-config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  fi

  systemctl enable --now docker
}

install_nginx_apt() {
  log "安装 Nginx"
  apt-get install -y nginx
  systemctl enable --now nginx
}

install_nginx_rpm() {
  log "安装 Nginx"
  if [ "${PKG_MANAGER}" = "dnf" ]; then
    dnf install -y nginx
  else
    yum install -y epel-release || true
    yum install -y nginx
  fi
  systemctl enable --now nginx
}

show_result() {
  echo
  echo "=============================="
  docker --version || true
  docker compose version || true
  nginx -v || true
  echo "------------------------------"
  systemctl is-active docker || true
  systemctl is-active nginx || true
  echo "------------------------------"
  timedatectl status || true
  echo "=============================="
}

main() {
  require_root
  detect_os
  set_dns

  case "${PKG_MANAGER}" in
    apt)
      sync_time_apt
      install_docker_apt
      install_nginx_apt
      ;;
    dnf|yum)
      sync_time_rpm
      install_docker_rpm
      install_nginx_rpm
      ;;
    *)
      die "暂不支持当前系统"
      ;;
  esac

  show_result
  log "执行完成"
}

main "$@"