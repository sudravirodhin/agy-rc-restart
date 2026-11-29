#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
SKILL_SRC="${SCRIPT_DIR}/skills/agy-rc-restart"
BIN_SRC="${SKILL_SRC}/scripts/agy-rc-restart"

PREFIX="${HOME}/.local"
GEMINI_DIR="${AGY_GEMINI_DIR:-${HOME}/.gemini}"
INSTALL_SKILL=0
INSTALL_PLUGIN=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: install.sh [options]

Install the `agy-rc-restart` CLI and optionally the Antigravity skill or plugin.

Options:
  --prefix <dir>    Installation prefix for `bin/agy-rc-restart` (default: ~/.local)
  --install-skill   Also install to ~/.gemini/config/skills/agy-rc-restart
  --install-plugin  Also install plugin bundle to ~/.gemini/config/plugins/agy-rc-restart
  --dry-run         Print planned actions without writing files
  -h, --help        Show this help message
EOF
}

while (($# > 0)); do
  case "$1" in
    --prefix)
      if (($# < 2)) || [[ -z "$2" ]]; then
        echo "Error: --prefix requires a non-empty path." >&2
        exit 2
      fi
      PREFIX="$2"
      shift 2
      ;;
    --prefix=*)
      PREFIX="${1#*=}"
      if [[ -z "$PREFIX" ]]; then
        echo "Error: --prefix requires a non-empty path." >&2
        exit 2
      fi
      shift
      ;;
    --install-skill)
      INSTALL_SKILL=1
      shift
      ;;
    --install-plugin)
      INSTALL_PLUGIN=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option '$1'." >&2
      usage >&2
      exit 2
      ;;
  esac
done

BIN_DEST="${PREFIX}/bin/agy-rc-restart"
SKILL_DEST="${GEMINI_DIR}/config/skills/agy-rc-restart"
PLUGIN_DEST="${GEMINI_DIR}/config/plugins/agy-rc-restart"

if (( DRY_RUN == 1 )); then
  echo "Dry run — no files modified:"
  echo "  Install CLI: ${BIN_SRC} -> ${BIN_DEST} (0755)"
  if (( INSTALL_SKILL == 1 )); then
    echo "  Install skill: ${SKILL_SRC} -> ${SKILL_DEST}"
  fi
  if (( INSTALL_PLUGIN == 1 )); then
    echo "  Install plugin: ${SCRIPT_DIR} -> ${PLUGIN_DEST}"
  fi
  exit 0
fi

mkdir -p "${PREFIX}/bin"
cp "${BIN_SRC}" "${BIN_DEST}"
chmod 755 "${BIN_DEST}"
echo "Installed CLI: ${BIN_DEST}"

if (( INSTALL_SKILL == 1 )); then
  mkdir -p "$(dirname "${SKILL_DEST}")"
  rm -rf "${SKILL_DEST}"
  cp -R "${SKILL_SRC}" "${SKILL_DEST}"
  chmod 755 "${SKILL_DEST}/scripts/agy-rc-restart"
  echo "Installed skill: ${SKILL_DEST}"
fi

if (( INSTALL_PLUGIN == 1 )); then
  mkdir -p "${PLUGIN_DEST}/skills"
  cp "${SCRIPT_DIR}/plugin.json" "${SCRIPT_DIR}/README.md" "${SCRIPT_DIR}/LICENSE" "${PLUGIN_DEST}/"
  rm -rf "${PLUGIN_DEST}/assets" "${PLUGIN_DEST}/skills/agy-rc-restart"
  cp -R "${SCRIPT_DIR}/assets" "${PLUGIN_DEST}/assets"
  cp -R "${SKILL_SRC}" "${PLUGIN_DEST}/skills/agy-rc-restart"
  chmod 755 "${PLUGIN_DEST}/skills/agy-rc-restart/scripts/agy-rc-restart"
  echo "Installed plugin: ${PLUGIN_DEST}"
fi

case ":${PATH:-}:" in
  *":${PREFIX}/bin:"*) ;;
  *)
    echo ""
    echo "Note: add '${PREFIX}/bin' to your PATH if not already present:"
    echo "  export PATH=\"${PREFIX}/bin:\$PATH\""
    ;;
esac
