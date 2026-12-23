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
  [ "$(uname -s)" = Darwin ] || fail "O Cosmos Vision só funciona no Mac."
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || fail "Precisa de um Mac com Apple Silicon (M1 ou mais novo)."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "Precisa do macOS 14 ou mais novo."
}

check_claude() {
  command -v claude >/dev/null || fail "Falta o Claude Code. Instale com:
  curl -fsSL https://claude.ai/install.sh | bash
Depois rode 'claude auth login', entre com a sua assinatura e repita a instalação."
  claude auth status </dev/null >/dev/null 2>&1 || fail "O Claude Code está sem login. Rode 'claude auth login' e repita a instalação."
  echo "ok: $(claude --version </dev/null)"
}

fetch_release() {
  curl -fsSL "$RELEASE_URL/cosmos-vision.tar.gz" -o "$TEMP/cosmos-vision.tar.gz" &&
    curl -fsSL "$RELEASE_URL/cosmos-vision.tar.gz.sha256" -o "$TEMP/cosmos-vision.tar.gz.sha256" ||
    fail "Não consegui baixar a última versão em $RELEASE_URL"
  (cd "$TEMP" && shasum -a 256 -c cosmos-vision.tar.gz.sha256) || fail "O download veio corrompido. Tente de novo."
  if [ -e "$INSTALL_DIR" ] && [ ! -f "$INSTALL_DIR/voice/brain.mjs" ]; then fail "$INSTALL_DIR já existe e não é uma instalação do Cosmos Vision."; fi
  if [ -e "$INSTALL_DIR/.git" ]; then fail "$INSTALL_DIR é um clone do código. Rode ./install.sh dentro dele."; fi
  mkdir -p "$INSTALL_DIR"
  rm -rf "${INSTALL_DIR:?}/$APP"
  tar -xzf "$TEMP/cosmos-vision.tar.gz" -C "$INSTALL_DIR" --strip-components 1
}

node_is_recent() {
  command -v node >/dev/null && command -v npm >/dev/null && [ "$(node -p 'process.versions.node.split(".")[0]')" -ge 20 ]
}

install_node() {
  local package="node-$NODE_VERSION-darwin-arm64.tar.gz" site="https://nodejs.org/dist/$NODE_VERSION"
  echo "Baixando o Node $NODE_VERSION só para esta pasta…"
  curl -fsSL "$site/$package" -o "$TEMP/$package"
  curl -fsSL "$site/SHASUMS256.txt" -o "$TEMP/SHASUMS256.txt"
  (cd "$TEMP" && grep " $package\$" SHASUMS256.txt | shasum -a 256 -c -) || fail "O download do Node veio corrompido. Tente de novo."
  rm -rf .runtime/node
  mkdir -p .runtime/node
  tar -xzf "$TEMP/$package" -C .runtime/node --strip-components 1
  hash -r
}

open_app() {
  if pgrep -x CosmosVision >/dev/null; then pkill -x CosmosVision; sleep 2; fi
  open "$APP"
  cat <<'TEXT'

Pronto. Falta liberar as permissões que o Mac pede:
  - Acessibilidade e Gravação de Tela: Ajustes > Privacidade e Segurança
  - Microfone e Reconhecimento de Fala: na primeira vez que você falar
Depois feche e abra o app. Para falar, aperte Control + Option + Espaço.
TEXT
}

main() {
  local source
  source="$(source_folder)"
  export PATH="${source:-$INSTALL_DIR}/.runtime/node/bin:$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
  TEMP="$(mktemp -d)"
  trap cleanup EXIT

  say "1/4 Conferindo o Mac e o Claude"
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
  codesign --verify --strict "$APP" || fail "A assinatura do app não confere."
  echo "ok: $PWD/$APP"

  say "3/4 Node e dependências"
  node_is_recent || install_node
  echo "ok: node $(node -v)"
  npm ci --omit=dev --ignore-scripts --no-audit --no-fund --loglevel=error </dev/null

  say "4/4 Abrindo"
  if [ "${COSMOS_VISION_NO_OPEN:-}" = 1 ]; then echo "pulado"; else open_app; fi
}

main "$@"
