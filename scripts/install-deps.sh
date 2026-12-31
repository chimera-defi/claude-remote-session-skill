#!/usr/bin/env bash
# Install crss runtime packages from deps/apt.txt on Debian/Ubuntu, then install
# gh from its official apt repository rather than assuming it is in the distro.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
APT_GET="${CRSS_DEPS_APT_GET:-apt-get}"
GH_KEYRING="${CRSS_DEPS_GH_KEYRING:-/etc/apt/keyrings/githubcli-archive-keyring.gpg}"
GH_SOURCES="${CRSS_DEPS_GH_SOURCES:-/etc/apt/sources.list.d/github-cli.list}"
GH_REPO="${CRSS_DEPS_GH_REPO:-https://cli.github.com/packages}"
GH_KEY_URL="${CRSS_DEPS_GH_KEY_URL:-https://cli.github.com/packages/githubcli-archive-keyring.gpg}"

as_root() {
  if [[ -n ${CRSS_DEPS_ROOT_CMD:-} ]]; then
    "$CRSS_DEPS_ROOT_CMD" "$@"
  elif [[ $(id -u) -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

apt() { as_root env DEBIAN_FRONTEND=noninteractive "$APT_GET" "$@"; }

packages=()
while IFS= read -r line || [[ -n $line ]]; do
  read -r -a words <<< "${line%$'\r'}"
  for p in "${words[@]}"; do
    [[ $p == \#* ]] && break
    [[ -n $p ]] && packages+=("$p")
  done
done < <(grep -vE '^[[:space:]]*(#|$)' "$ROOT/deps/apt.txt")
if [[ ${#packages[@]} -eq 0 ]]; then
  echo "install-deps: no packages in $ROOT/deps/apt.txt" >&2
  exit 1
fi

apt update
apt install -y "${packages[@]}"

if ! command -v gh >/dev/null 2>&1 || [[ ! -f "$GH_KEYRING" || ! -f "$GH_SOURCES" ]]; then
  arch=$(dpkg --print-architecture)
  as_root mkdir -p -m 755 -- "$(dirname -- "$GH_KEYRING")"
  key_new="${GH_KEYRING}.new"
  if ! curl -fsSL -- "$GH_KEY_URL" | as_root tee -- "$key_new" >/dev/null; then
    as_root rm -f -- "$key_new"
    exit 1
  fi
  as_root chmod 644 -- "$key_new"
  as_root mv -f -- "$key_new" "$GH_KEYRING"
  as_root mkdir -p -m 755 -- "$(dirname -- "$GH_SOURCES")"
  printf 'deb [arch=%s signed-by=%s] %s stable main\n' "$arch" "$GH_KEYRING" "$GH_REPO" |
    as_root tee -- "$GH_SOURCES" >/dev/null
  as_root chmod 644 -- "$GH_SOURCES"
  apt update
  apt install -y gh
fi

if ! command -v claude >/dev/null 2>&1; then
  echo "install-deps: Claude Code CLI not found on PATH; install it before using crss" >&2
fi
