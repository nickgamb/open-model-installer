#!/bin/bash
#
# Removes what open-model-installer added to this computer, and nothing else.
#
# The installer keeps a list of the things it installed itself. Anything that
# was already here before it ran is not on that list and is left alone.
#
#   ./uninstall.sh               ask before each group
#   ./uninstall.sh --dry-run     show what would be removed
#   ./uninstall.sh --keep-models leave downloaded models in place
#   ./uninstall.sh --yes         remove everything on the list without asking

set -euo pipefail

CONFIG_DIR="${OMI_CONFIG_DIR:-$HOME/.config/open-model-installer}"
MANIFEST="$CONFIG_DIR/installed"
OLLAMA_URL="http://127.0.0.1:11434"
OMLX_SETTINGS="$HOME/.omlx/settings.json"
YES=0 DRY=0 KEEP_MODELS=0

while [ $# -gt 0 ]; do
  case "$1" in
    -y|--yes)      YES=1 ;;
    --dry-run)     DRY=1 ;;
    --keep-models) KEEP_MODELS=1 ;;
    -h|--help)     sed -n '3,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)             echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

has() { command -v "$1" >/dev/null 2>&1; }
note() { printf '  %s\n' "$*"; }

run() {
  if [ "$DRY" = 1 ]; then printf '  would run: %s\n' "$*"; else "$@" || note "That step failed; carrying on."; fi
}

ask() { # ask "Question" -> 0 for yes
  local a=""
  if [ "$YES" = 1 ] || [ "$DRY" = 1 ]; then return 0; fi
  if [ ! -r /dev/tty ]; then return 1; fi
  printf '%s [y/N] ' "$1" >/dev/tty
  IFS= read -r a </dev/tty || a=""
  case "$a" in y|Y|yes|Yes) return 0 ;; *) return 1 ;; esac
}

# entries KIND: the rest of each manifest line that starts with KIND
entries() { if [ -r "$MANIFEST" ]; then sed -n "s/^$1 //p" "$MANIFEST"; fi; }

if [ ! -r "$MANIFEST" ] && [ ! -d "$CONFIG_DIR" ]; then
  echo "Nothing to remove: open-model-installer has not installed anything for this user."
  exit 0
fi

echo "open-model-installer uninstall"
if [ "$DRY" = 1 ]; then echo "Dry run: nothing will be removed."; fi

# ---- models (while their servers are still here to delete them cleanly)

MODELS="$(entries model)"
if [ -n "$MODELS" ] && [ "$KEEP_MODELS" = 0 ]; then
  printf '\nDownloaded models:\n'
  printf '%s\n' "$MODELS" | sed 's/^/  /'
  if ask "Delete these models?"; then
    while read -r svc ref; do
      [ -n "$svc" ] || continue
      if [ "$svc" = ollama ]; then
        if has ollama && curl -fsS --max-time 3 "$OLLAMA_URL/api/version" >/dev/null 2>&1; then
          run ollama rm "$ref"
        else
          note "Ollama is not running, so $ref was left. Start Ollama and run: ollama rm $ref"
        fi
      elif has jq && [ -r "$OMLX_SETTINGS" ]; then
        port="$(jq -r '.server.port // 8000' "$OMLX_SETTINGS")"
        if curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
          if [ "$DRY" = 1 ]; then
            printf '  would delete: %s from oMLX\n' "$ref"
          else
            printf 'Authorization: Bearer %s\n' "$(jq -r '.auth.api_key // empty' "$OMLX_SETTINGS")" |
              curl -fsS --max-time 120 -X DELETE -H @- "http://127.0.0.1:$port/admin/api/hf/models/${ref##*/}" >/dev/null ||
              note "oMLX would not delete ${ref##*/}; remove it from oMLX's model list."
          fi
        else
          note "oMLX is not running, so ${ref##*/} was left. Remove it from oMLX's model list."
        fi
      fi
    done <<<"$MODELS"
  fi
fi

# ---- clients and servers

PACKAGES="$( (entries formula | sed 's/^/formula /'; entries cask | sed 's/^/cask /'; entries npm | sed 's/^/npm /') )"
if [ -n "$PACKAGES" ]; then
  printf '\nInstalled by open-model-installer:\n'
  printf '%s\n' "$PACKAGES" | sed 's/^/  /'
  if ask "Uninstall these?"; then
    while read -r kind name; do
      [ -n "$kind" ] || continue
      case "$kind $name" in
        "formula ollama") if has brew; then run brew services stop ollama; fi ;;
        "cask omlx")      if has omlx; then run omlx stop; fi ;;
      esac
      case "$kind" in
        formula) run brew uninstall "$name" ;;
        cask)    run brew uninstall --cask "$name" ;;
        npm)     run npm uninstall -g "$name" ;;
      esac
    done <<<"$PACKAGES"
  fi
fi

SCRIPTS="$(entries script)"
if [ -n "$SCRIPTS" ]; then
  printf '\nThese were installed by their own installers, so remove them their way:\n'
  while read -r name; do
    case "$name" in
      ollama)   note "Ollama: see the uninstall section of https://docs.ollama.com/linux" ;;
      opencode) note "OpenCode: it lives in ~/.opencode; see https://opencode.ai/docs" ;;
      claude)   note "Claude Code: see https://code.claude.com/docs/en/setup" ;;
      *)        note "$name" ;;
    esac
  done <<<"$SCRIPTS"
fi

# ---- the launcher and this project's own settings

LAUNCHERS="$(entries launcher)"
if [ -n "$LAUNCHERS" ]; then
  while read -r path; do
    # Only remove a file that is really this project's launcher.
    if [ -f "$path" ] && grep -q "open-model-installer launcher" "$path" 2>/dev/null; then run rm -f "$path"; fi
  done <<<"$LAUNCHERS"
fi

if [ -r "$CONFIG_DIR/ollama.pid" ]; then run kill "$(cat "$CONFIG_DIR/ollama.pid")"; fi

if grep -qx homebrew "$MANIFEST" 2>/dev/null; then
  printf '\nHomebrew itself is left installed. To remove it, see https://brew.sh\n'
fi

# Remove this project's own files, then its folder if nothing else is in it.
for f in config installed ollama.log ollama.pid; do
  if [ -e "$CONFIG_DIR/$f" ]; then run rm -f "$CONFIG_DIR/$f"; fi
done
if [ "$DRY" = 0 ]; then rmdir "$CONFIG_DIR" 2>/dev/null || true; fi

printf '\nDone.\n'
