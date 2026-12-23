#!/bin/bash
set -euo pipefail

REPO="esquyna360/cosmos-vision"
RELEASE_URL="${COSMOS_VISION_RELEASE_URL:-https://github.com/$REPO/releases/latest/download}"
INSTALL_DIR="${COSMOS_VISION_DIR:-$HOME/cosmos-vision}"
NODE_VERSION="v24.24.0"
APP="build/Cosmos Vision.app"
TEMP=""

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
fail() { printf '\n\033[31m%s\033[0m\n' "$1" >&2; exit 1; }
cleanup() { [ -z "$TEMP" ] || rm -rf "$TEMP"; }

source_folder() {
  local script="${BASH_SOURCE[0]:-}" folder
  [ -f "$script" ] || return 0
  folder="$(cd "$(dirname "$script")" && pwd)"
  [ ! -e "$folder/.git" ] || echo "$folder"
}

check_mac() {
  [ "$(uname -s)" = Darwin ] || fail "Cosmos Vision only runs on a Mac."
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || fail "It needs a Mac with Apple Silicon (M1 or newer)."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "It needs macOS 14 or newer."
}

check_claude() {
  command -v claude >/dev/null || fail "Claude Code is missing. Install it with:
  curl -fsSL https://claude.ai/install.sh | bash
Then run 'claude auth login', sign in with your subscription and run this again."
  claude auth status </dev/null >/dev/null 2>&1 || fail "Claude Code is not logged in. Run 'claude auth login' and run this again."
  echo "ok: $(claude --version </dev/null)"
}

fetch_release() {
  curl -fsSL "$RELEASE_URL/cosmos-vision.tar.gz" -o "$TEMP/cosmos-vision.tar.gz" &&
    curl -fsSL "$RELEASE_URL/cosmos-vision.tar.gz.sha256" -o "$TEMP/cosmos-vision.tar.gz.sha256" ||
    fail "Could not download the latest version from $RELEASE_URL"
  (cd "$TEMP" && shasum -a 256 -c cosmos-vision.tar.gz.sha256) || fail "The download is corrupted. Try again."
  if [ -e "$INSTALL_DIR" ] && [ ! -f "$INSTALL_DIR/voice/brain.mjs" ]; then fail "$INSTALL_DIR already exists and is not a Cosmos Vision install."; fi
  if [ -e "$INSTALL_DIR/.git" ]; then fail "$INSTALL_DIR is a clone of the code. Run ./install.sh inside it."; fi
  mkdir -p "$INSTALL_DIR"
  rm -rf "${INSTALL_DIR:?}/$APP"
  tar -xzf "$TEMP/cosmos-vision.tar.gz" -C "$INSTALL_DIR" --strip-components 1
}

node_is_recent() {
  command -v node >/dev/null && command -v npm >/dev/null && [ "$(node -p 'process.versions.node.split(".")[0]')" -ge 20 ]
}

install_node() {
  local package="node-$NODE_VERSION-darwin-arm64.tar.gz" site="https://nodejs.org/dist/$NODE_VERSION"
  echo "Downloading Node $NODE_VERSION for this folder only…"
  curl -fsSL "$site/$package" -o "$TEMP/$package"
  curl -fsSL "$site/SHASUMS256.txt" -o "$TEMP/SHASUMS256.txt"
  (cd "$TEMP" && grep " $package\$" SHASUMS256.txt | shasum -a 256 -c -) || fail "The Node download is corrupted. Try again."
  rm -rf .runtime/node
  mkdir -p .runtime/node
  tar -xzf "$TEMP/$package" -C .runtime/node --strip-components 1
  hash -r
}

open_app() {
  if pgrep -x CosmosVision >/dev/null; then pkill -x CosmosVision; sleep 2; fi
  open "$APP"
  if [ -t 1 ]; then
    node mcp/cli.mjs setup || true
    echo "To let Claude Code control the Mac too: cd '$PWD' && node mcp/cli.mjs setup --tools"
  else
    printf '\nInstalled. Next: cd "%s" && node mcp/cli.mjs setup --wait 100\n' "$PWD"
  fi
}

main() {
  local source
  source="$(source_folder)"
  export PATH="${source:-$INSTALL_DIR}/.runtime/node/bin:$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
  TEMP="$(mktemp -d)"
  trap cleanup EXIT

  say "1/4 Checking the Mac and Claude"
  check_mac
  check_claude

  say "2/4 Cosmos Vision"
  if [ -n "$source" ]; then
    cd "$source"
    ./scripts/build-app.sh
  else
    fetch_release
    cd "$INSTALL_DIR"
  fi
  codesign --verify --strict "$APP" || fail "The app signature does not match."
  echo "ok: $PWD/$APP"

  say "3/4 Node and dependencies"
  node_is_recent || install_node
  echo "ok: node $(node -v)"
  npm ci --omit=dev --ignore-scripts --no-audit --no-fund --loglevel=error </dev/null

  say "4/4 Opening"
  if [ "${COSMOS_VISION_NO_OPEN:-}" = 1 ]; then echo "skipped"; else open_app; fi
}

main "$@"
