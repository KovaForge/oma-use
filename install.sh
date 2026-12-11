#!/usr/bin/env bash
# Zero-sudo user-space installer for oma-use (Omarchy Linux / Hyprland)
# Usage:
#   ./install.sh [--with-deps] [--install-skills]
#   ./install.sh [--no-skills]            # same as the default (CLI only)
#
# FORK PATCH: 1 — skill installation is opt-in; the default install is CLI + libs only.
# The upstream installer always created ~/.agents/skills/oma-use and symlinked it into every
# coding-agent harness directory it found (~/.claude, ~/.codex, ~/.gemini, ~/.config/opencode).
# That silently modified unrelated tools' configuration, so skills are now installed only when
# --install-skills is passed explicitly.

set -euo pipefail

WITH_DEPS=false
INSTALL_SKILLS=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-deps) WITH_DEPS=true; shift ;;
    --install-skills) INSTALL_SKILLS=true; shift ;;
    --no-skills) INSTALL_SKILLS=false; shift ;;
    -h|--help)
      echo "Usage: install.sh [--with-deps] [--install-skills] [--no-skills]" >&2
      echo "  --with-deps      Also install missing optional Omarchy packages (e.g. sway for oma-use bg)" >&2
      echo "  --install-skills Also install the agent skill and link it into agent harness skill dirs" >&2
      echo "  --no-skills      Install CLI + libs only (default)" >&2
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

# FORK PATCH: 1 — install from this fork by default so the installed copy matches the patches.
REPO_URL="${OMA_USE_REPO_URL:-https://github.com/KovaForge/oma-use.git}"
BIN_DIR="${OMA_USE_BIN_DIR:-$HOME/.local/bin}"
LIB_DIR="${OMA_USE_LIB_DIR:-$HOME/.local/lib/oma-use}"
SKILL_DIR="${OMA_USE_SKILL_DIR:-$HOME/.agents/skills/oma-use}"

SRC_DIR=""
TMP_CLONE=""
cleanup() {
  if [[ -n $TMP_CLONE && -d $TMP_CLONE ]]; then
    rm -rf "$TMP_CLONE"
  fi
}
trap cleanup EXIT

if [[ -n ${BASH_SOURCE[0]:-} && -f "$(dirname -- "${BASH_SOURCE[0]}")/bin/oma-use" ]]; then
  SRC_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
else
  command -v git >/dev/null 2>&1 || { echo "oma-use install: git is required" >&2; exit 1; }
  TMP_CLONE=$(mktemp -d)
  git clone --depth 1 "$REPO_URL" "$TMP_CLONE"
  SRC_DIR="$TMP_CLONE"
fi

# FORK PATCH: 1 — SKILL_DIR is only created when skills are requested.
mkdir -p "$BIN_DIR" "$LIB_DIR"

install -m 0755 "$SRC_DIR/bin/oma-use" "$BIN_DIR/oma-use"
install -m 0755 "$SRC_DIR/bin/oma-use-bg" "$BIN_DIR/oma-use-bg"
for f in "$SRC_DIR"/bin/omarchy-hyprland-window-*; do
  install -m 0755 "$f" "$BIN_DIR/$(basename "$f")"
done
install -m 0644 "$SRC_DIR/lib/oma-use-hypr.sh" "$LIB_DIR/oma-use-hypr.sh"
install -m 0755 "$SRC_DIR/lib/oma-use-bg-pointer.py" "$LIB_DIR/oma-use-bg-pointer.py"
install -m 0755 "$SRC_DIR/lib/oma-use-a11y.py" "$LIB_DIR/oma-use-a11y.py"
# FORK PATCH: 2 — new OCR helper (finds on-screen text and its coordinates).
install -m 0755 "$SRC_DIR/lib/oma-use-ocr.py" "$LIB_DIR/oma-use-ocr.py"
# FORK PATCH: 3 — headless Hyprland backend helper (sourced by oma-use-bg).
install -m 0644 "$SRC_DIR/lib/oma-use-bg-hyprland.sh" "$LIB_DIR/oma-use-bg-hyprland.sh"

# Wire the agent skill into any installed coding-agent harness skill directories.
# FORK PATCH: 1 — opt-in only.
linked=()
if [[ $INSTALL_SKILLS == true ]]; then
  mkdir -p "$SKILL_DIR"
  install -m 0644 "$SRC_DIR/skill/SKILL.md" "$SKILL_DIR/SKILL.md"
  for harness_skills in \
    "$HOME/.claude/skills" \
    "$HOME/.codex/skills" \
    "$HOME/.gemini/config/skills" \
    "$HOME/.config/opencode/skills"; do
    if [[ -d $harness_skills ]]; then
      ln -sfn "$SKILL_DIR" "$harness_skills/oma-use"
      linked+=("$harness_skills/oma-use")
    fi
  done
fi

echo "Installed oma-use into $BIN_DIR"
echo "Installed oma-use libraries into $LIB_DIR"
if [[ $INSTALL_SKILLS == true ]]; then
  echo "Installed agent skill into $SKILL_DIR"
  if (( ${#linked[@]} > 0 )); then
    printf 'Linked skill into: %s\n' "${linked[*]}"
  fi
else
  echo "Skipped agent skill installation (pass --install-skills to enable it)"
fi

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo ""
    echo "Note: $BIN_DIR is not on your PATH. Add this to ~/.bashrc or ~/.zshrc:"
    echo "  export PATH=\"$BIN_DIR:$PATH\""
    ;;
esac

if [[ $WITH_DEPS == true ]] && ! command -v sway >/dev/null 2>&1; then
  if command -v omarchy >/dev/null 2>&1; then
    echo ""
    echo "Installing sway for oma-use bg..."
    omarchy pkg add sway || true
  fi
fi

if [[ -x "$BIN_DIR/oma-use" ]]; then
  echo ""
  "$BIN_DIR/oma-use" doctor || true
  if ! command -v sway >/dev/null 2>&1; then
    echo ""
    echo "Tip: For the isolated hidden display (oma-use bg), install sway once:"
    echo "  omarchy pkg add sway"
    echo "  (or use the headless Hyprland backend: oma-use bg start --compositor hyprland)"
  fi
fi
