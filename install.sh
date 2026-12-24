#!/bin/bash
#
# open-model-installer: local AI on your own computer, set up with one command.
#
# It asks three questions (which model server, which AI client, which models),
# installs what is missing, downloads the models, and leaves you with one
# command, `ai`, that starts it all.
#
#   ./install.sh                 ask the questions
#   ./install.sh --dry-run       show what would happen, change nothing
#   ./install.sh --help          every option
#
# Built for Apple Silicon Macs; also runs on Intel Macs and Linux.
# Written for the bash 3.2 that ships with macOS. Safe to run again: it skips
# whatever is already in place.

set -euo pipefail

# Everything below sits inside one { } block so that bash reads the whole
# script before running any of it. That makes "curl ... | bash" safe: a
# half-downloaded script does nothing, and no step can swallow the rest of it.
{

VERSION="0.1.0"
REPO="${OMI_REPO:-nickgamb/open-model-installer}"
RAW_BASE="${OMI_RAW_BASE:-https://raw.githubusercontent.com/$REPO/main}"
CONFIG_DIR="${OMI_CONFIG_DIR:-$HOME/.config/open-model-installer}"
BIN_DIR="${OMI_BIN_DIR:-}"                  # default: Homebrew's bin, or ~/.local/bin on Linux
LAUNCHER_NAME="${OMI_LAUNCHER:-ai}"
OLLAMA_URL="http://127.0.0.1:11434"
OMLX_SETTINGS="$HOME/.omlx/settings.json"
TTY="/dev/tty"

OPT_SERVER="" OPT_CLIENT="" OPT_MODELS="" OPT_MODELS_FILE=""
YES=0 DRY=0 PLAIN=0 SMOKE=1 LIST_ONLY=0

# ------------------------------------------------------------------ output

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
  B=$'\033[1m' D=$'\033[2m' G=$'\033[32m' Y=$'\033[33m' R=$'\033[31m' C=$'\033[36m' N=$'\033[0m'
else
  B="" D="" G="" Y="" R="" C="" N=""
fi

say()  { printf '%s\n' "$*"; }
step() { printf '\n%s==>%s %s%s%s\n' "$C" "$N" "$B" "$*" "$N"; }
ok()   { printf '  %s✓%s %s\n' "$G" "$N" "$*"; }
note() { printf '  %s\n' "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$N" "$*" >&2; }
die()  { printf '\n%sError:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

# Run a command that changes the computer, or only print it under --dry-run.
run() {
  if [ "$DRY" = 1 ]; then
    printf '  %swould run:%s %s\n' "$D" "$N" "$*"
  else
    "$@"
  fi
}

server_help() {
  cat <<EOF
  A model server downloads AI models and runs them on this computer.

  ${B}oMLX${N}     Choose it on an Apple Silicon Mac (M1 or newer) with macOS 15 or
           newer. It is built for those Macs: in our tests it used less
           memory than Ollama and started on long prompts sooner.
  ${B}Ollama${N}   Choose it everywhere else: Intel Macs, older macOS, Linux. It
           runs on almost anything and has the largest model library.
  ${B}Both${N}     Install the two side by side (Apple Silicon Macs only) and
           switch between them whenever you like.
EOF
}

usage() {
  cat <<EOF
open-model-installer $VERSION: local AI on your own computer

Usage: install.sh [options]

With no options it asks what you want. Every question has a flag, so the
whole install can also run unattended.

  --server NAME      ollama, omlx or both
  --client NAME      opencode, codex, claude or chat
  --models LIST      comma-separated ids from the model list, or "recommended"
                     (with --server both, "ollama:ID" picks that server's copy)
  --models-file F    use this model list instead of the project's models.conf
  --list-models      print the model list for this computer and exit
  -y, --yes          accept the recommended answer to anything not given
  --dry-run          show every step without changing anything
  --no-test          skip the final check that the model answers
  --plain            numbered prompts instead of arrow-key menus
  -h, --help         this help
  --version          print the version

Which model server?

EOF
  server_help
}

# ------------------------------------------------------------------ arguments

need_value() { [ $# -ge 2 ] || die "$1 needs a value. See --help."; }

while [ $# -gt 0 ]; do
  case "$1" in
    --server|--service) need_value "$@"; OPT_SERVER="$2"; shift ;;
    --client)       need_value "$@"; OPT_CLIENT="$2"; shift ;;
    --models)       need_value "$@"; OPT_MODELS="$2"; shift ;;
    --models-file)  need_value "$@"; OPT_MODELS_FILE="$2"; shift ;;
    --list-models)  LIST_ONLY=1 ;;
    -y|--yes)       YES=1 ;;
    --dry-run)      DRY=1 ;;
    --no-test)      SMOKE=0 ;;
    --plain)        PLAIN=1 ;;
    -h|--help)      usage; exit 0 ;;
    --version)      say "$VERSION"; exit 0 ;;
    *)              die "Unknown option: $1. See --help." ;;
  esac
  shift
done

# Questions are asked on the terminal itself, never on standard input, so
# detach standard input when it is a pipe (as it is under "curl ... | bash").
if [ ! -t 0 ]; then exec </dev/null; fi

case "$OPT_SERVER" in ""|ollama|omlx|both) ;; *) die "--server must be ollama, omlx or both." ;; esac
case "$OPT_CLIENT" in ""|opencode|codex|claude|chat) ;; *) die "--client must be opencode, codex, claude or chat." ;; esac

# ------------------------------------------------------------------ prompts

have_tty() { [ -r "$TTY" ] && [ -w "$TTY" ] && (exec <"$TTY") 2>/dev/null; }

interactive() { [ "$YES" = 0 ] && have_tty; }

fancy() { [ "$PLAIN" = 0 ] && [ "${TERM:-dumb}" != "dumb" ] && have_tty; }

CATALOG_TMP=""
cleanup() {
  if have_tty; then printf '\033[?25h' >"$TTY"; fi
  if [ -n "$CATALOG_TMP" ]; then rm -f "$CATALOG_TMP"; fi
}
trap cleanup EXIT
trap 'printf "\n"; exit 130' INT

# Sets KEY to up, down, space, enter, esc or the character typed.
read_key() {
  local k="" rest=""
  IFS= read -rsn1 k <"$TTY" || true
  if [ "$k" = $'\033' ]; then
    IFS= read -rsn2 -t 1 rest <"$TTY" || true
    case "$rest" in
      '[A'|'OA') KEY=up ;;
      '[B'|'OB') KEY=down ;;
      *)         KEY=esc ;;
    esac
  elif [ -z "$k" ]; then KEY=enter
  elif [ "$k" = " " ]; then KEY=space
  else KEY="$k"
  fi
}

# ask_yes_no "Question" default(y|n) -> returns 0 for yes
ask_yes_no() {
  local q="$1" def="${2:-y}" hint="[Y/n]" a=""
  if [ "$def" = n ]; then hint="[y/N]"; fi
  if ! interactive; then [ "$def" = y ]; return; fi
  while true; do
    printf '%s %s ' "$q" "$hint" >"$TTY"
    IFS= read -r a <"$TTY" || a=""
    case "$a" in
      "")          [ "$def" = y ]; return ;;
      y|Y|yes|Yes) return 0 ;;
      n|N|no|No)   return 1 ;;
    esac
  done
}

# menu_one default_index label... -> MENU_RESULT (index from 0)
menu_one() {
  local cur="$1" i a
  shift
  local n=$#
  local labels=("$@")
  MENU_RESULT=$cur
  if ! interactive; then return; fi
  if ! fancy; then
    for ((i = 0; i < n; i++)); do printf '  %d) %s\n' $((i + 1)) "${labels[$i]}" >"$TTY"; done
    while true; do
      printf 'Number [%d]: ' $((cur + 1)) >"$TTY"
      IFS= read -r a <"$TTY" || a=""
      if [ -z "$a" ]; then return; fi
      case "$a" in *[!0-9]*) continue ;; esac
      if [ "$a" -ge 1 ] && [ "$a" -le "$n" ]; then MENU_RESULT=$((a - 1)); return; fi
    done
  fi
  printf '%s  ↑/↓ to move, Enter to choose%s\n' "$D" "$N" >"$TTY"
  printf '\033[?25l' >"$TTY"
  while true; do
    for ((i = 0; i < n; i++)); do
      if [ "$i" -eq "$cur" ]; then printf '\r\033[K  %s❯ %s%s\n' "$C" "${labels[$i]}" "$N"
      else printf '\r\033[K    %s\n' "${labels[$i]}"; fi
    done >"$TTY"
    read_key
    case "$KEY" in
      up|k)   cur=$(((cur - 1 + n) % n)) ;;
      down|j) cur=$(((cur + 1) % n)) ;;
      [1-9])  if [ "$KEY" -le "$n" ]; then cur=$((KEY - 1)); fi ;;
      enter)  break ;;
    esac
    printf '\033[%dA' "$n" >"$TTY"
  done
  printf '\033[?25h' >"$TTY"
  MENU_RESULT=$cur
}

# menu_many: reads PICK_LABEL[], PICK_ON[] (0/1) and PICK_OFF[] (1 = cannot
# be chosen); leaves the choice in PICK_ON[].
menu_many() {
  local n=${#PICK_LABEL[@]} cur=0 i a mark word
  if ! interactive; then return; fi
  if ! fancy; then
    local defaults=""
    for ((i = 0; i < n; i++)); do
      printf '  %d) %s\n' $((i + 1)) "${PICK_LABEL[$i]}" >"$TTY"
      if [ "${PICK_ON[$i]}" = 1 ]; then defaults="$defaults $((i + 1))"; fi
    done
    defaults="${defaults# }"
    while true; do
      printf 'Numbers, separated by spaces [%s]: ' "$defaults" >"$TTY"
      IFS= read -r a <"$TTY" || a=""
      if [ -z "$a" ]; then return; fi
      case "$a" in *[!0-9\ ]*) continue ;; esac
      for ((i = 0; i < n; i++)); do PICK_ON[i]=0; done
      for word in $a; do
        if [ "$word" -ge 1 ] && [ "$word" -le "$n" ] && [ "${PICK_OFF[$((word - 1))]}" = 0 ]; then
          PICK_ON[word - 1]=1
        fi
      done
      return
    done
  fi
  printf '%s  ↑/↓ to move, Space to tick, Enter when done%s\n' "$D" "$N" >"$TTY"
  printf '\033[?25l' >"$TTY"
  while true; do
    for ((i = 0; i < n; i++)); do
      mark="[ ]"
      if [ "${PICK_ON[$i]}" = 1 ]; then mark="[${G}x${N}]"; fi
      if [ "${PICK_OFF[$i]}" = 1 ]; then mark="${D} - ${N}"; fi
      if [ "$i" -eq "$cur" ]; then printf '\r\033[K  %s❯%s %s %s\n' "$C" "$N" "$mark" "${PICK_LABEL[$i]}"
      else printf '\r\033[K    %s %s\n' "$mark" "${PICK_LABEL[$i]}"; fi
    done >"$TTY"
    read_key
    case "$KEY" in
      up|k)   cur=$(((cur - 1 + n) % n)) ;;
      down|j) cur=$(((cur + 1) % n)) ;;
      space)  if [ "${PICK_OFF[$cur]}" = 0 ]; then PICK_ON[cur]=$((1 - PICK_ON[cur])); fi ;;
      enter)  break ;;
    esac
    printf '\033[%dA' "$n" >"$TTY"
  done
  printf '\033[?25h' >"$TTY"
}

# ------------------------------------------------------------------ this computer

has() { command -v "$1" >/dev/null 2>&1; }

has curl || die "curl is needed. Install it and run this again."

case "$(uname -s)" in
  Darwin) OS=mac ;;
  Linux)  OS=linux ;;
  *)      die "This installer runs on macOS and Linux. On Windows, run it inside WSL." ;;
esac
ARCH="$(uname -m)"

KIND=other                      # what the model list calls this computer
if [ "$OS" = mac ] && [ "$ARCH" = arm64 ]; then KIND=apple; fi

if [ "$OS" = mac ]; then
  OS_NAME="macOS $(sw_vers -productVersion)"
  OS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
  RAM_GB=$(($(sysctl -n hw.memsize) / 1073741824))
  CHIP="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Mac")"
else
  # shellcheck disable=SC1091
  OS_NAME="$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Linux}" || printf 'Linux')"
  OS_MAJOR=0
  # /proc/meminfo reports a little under the installed size, so round up.
  RAM_GB="$(awk '/^MemTotal:/ {printf "%d", ($2 + 1048575) / 1048576}' /proc/meminfo)"
  CHIP="$(awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || true)"
  [ -n "$CHIP" ] || CHIP="$ARCH"
  if has nvidia-smi; then
    GPU="$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -1 || true)"
    if [ -n "$GPU" ]; then CHIP="$CHIP · $GPU"; fi
  fi
fi
FREE_GB="$(df -Pk "$HOME" | awk 'NR==2 {printf "%d", $4 / 1048576}')"

OMLX_OK=0
if [ "$KIND" = apple ] && [ "$OS_MAJOR" -ge 15 ]; then OMLX_OK=1; fi

# ------------------------------------------------------------------ model list

CAT_ID=() CAT_SVC=() CAT_REF=() CAT_GB=() CAT_RAM=() CAT_SET=() CAT_NAME=() CAT_NOTE=()

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

load_catalog() {
  local file="$1" line id svc ref on gb ram set name note lineno=0
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="$(trim "$line")"
    case "$line" in ""|"#"*) continue ;; esac
    IFS='|' read -r id svc ref on gb ram set name note <<<"$line"
    id="$(trim "$id")" svc="$(trim "$svc")" ref="$(trim "$ref")" on="$(trim "$on")" gb="$(trim "$gb")"
    ram="$(trim "$ram")" set="$(trim "$set")" name="$(trim "$name")" note="$(trim "$note")"
    # The list may come from the network, so nothing in it is trusted as-is.
    case "$id" in ""|*[!a-z0-9.-]*) die "model list line $lineno: bad id '$id'." ;; esac
    case "$svc" in ollama|omlx) ;; *) die "model list line $lineno: server must be ollama or omlx." ;; esac
    case "$ref" in ""|*[!A-Za-z0-9._:/-]*|-*) die "model list line $lineno: bad ref '$ref'." ;; esac
    case "$on" in apple|other|any) ;; *) die "model list line $lineno: 'runs on' must be apple, other or any." ;; esac
    case "$gb" in ""|*[!0-9.]*) die "model list line $lineno: bad download size '$gb'." ;; esac
    case "$ram" in ""|*[!0-9]*) die "model list line $lineno: bad memory size '$ram'." ;; esac
    [ -n "$name" ] || die "model list line $lineno: missing name."
    # Keep only what can run here.
    if [ "$on" != any ] && [ "$on" != "$KIND" ]; then continue; fi
    CAT_ID+=("$id") CAT_SVC+=("$svc") CAT_REF+=("$ref") CAT_GB+=("$gb")
    CAT_RAM+=("$ram") CAT_SET+=("$set") CAT_NAME+=("$name") CAT_NOTE+=("$note")
  done <"$file"
  [ "${#CAT_ID[@]}" -gt 0 ] || die "The model list has nothing for this computer."
}

# When run from a copy of the project, use the model list beside this script;
# when piped in from the web there is no script file, so it is downloaded.
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
fi

find_catalog() {
  if [ -n "$OPT_MODELS_FILE" ]; then
    [ -r "$OPT_MODELS_FILE" ] || die "Cannot read $OPT_MODELS_FILE."
    CATALOG="$OPT_MODELS_FILE"
  elif [ -n "$SCRIPT_DIR" ] && [ -r "$SCRIPT_DIR/models.conf" ]; then
    CATALOG="$SCRIPT_DIR/models.conf"
  else
    CATALOG_TMP="$(mktemp "${TMPDIR:-/tmp}/open-model-installer.XXXXXX")"
    curl -fsSL --max-time 30 "$RAW_BASE/models.conf" -o "$CATALOG_TMP" ||
      die "Could not download the model list from $RAW_BASE/models.conf."
    CATALOG="$CATALOG_TMP"
  fi
}

# ------------------------------------------------------------------ what is here

BREW=""
find_brew() {
  local p
  if has brew; then BREW="$(command -v brew)"; return 0; fi
  for p in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$p" ]; then BREW="$p"; return 0; fi
  done
  return 1
}

ollama_installed() { has ollama; }
ollama_up() { curl -fsS --max-time 3 "$OLLAMA_URL/api/version" >/dev/null 2>&1; }

omlx_installed() { has omlx || [ -d /Applications/oMLX.app ]; }
omlx_cli() { if has omlx; then command -v omlx; else printf '%s' "$HOME/.omlx/bin/omlx"; fi; }
omlx_port() { jq -r '.server.port // 8000' "$OMLX_SETTINGS" 2>/dev/null || echo 8000; }
omlx_key() { jq -r '.auth.api_key // empty' "$OMLX_SETTINGS" 2>/dev/null || true; }
omlx_configured() { [ -r "$OMLX_SETTINGS" ] && has jq && [ -n "$(omlx_key)" ]; }
omlx_up() { curl -fsS --max-time 3 "http://127.0.0.1:$(omlx_port)/health" >/dev/null 2>&1; }

# omlx_api METHOD PATH [JSON]: the key goes in on standard input, so it never
# shows up in the process list.
omlx_api() {
  local method="$1" path="$2" body="${3:-}"
  local args=(-fsS --max-time 60 -X "$method" -H @- "http://127.0.0.1:$(omlx_port)$path")
  if [ -n "$body" ]; then args+=(-H "Content-Type: application/json" --data "$body"); fi
  printf 'Authorization: Bearer %s\n' "$(omlx_key)" | curl "${args[@]}"
}

# model_present SERVER REF
model_present() {
  local svc="$1" ref="$2"
  if [ "$svc" = ollama ]; then
    ollama_installed || return 1
    if ollama_up; then
      ollama list 2>/dev/null | awk 'NR > 1 {print $1}' | grep -qxF "$ref"
    else
      # Ollama is stopped, so look for the model in its store on disk.
      local name="${ref%%:*}" tag="${ref#*:}" store
      for store in "${OLLAMA_MODELS:-}" "$HOME/.ollama/models" /usr/share/ollama/.ollama/models; do
        if [ -n "$store" ] && [ -f "$store/manifests/registry.ollama.ai/library/$name/$tag" ]; then return 0; fi
      done
      return 1
    fi
  else
    omlx_configured && omlx_up || return 1
    omlx_api GET /v1/models 2>/dev/null |
      jq -e --arg n "${ref##*/}" 'any(.data[]?; .id == $n)' >/dev/null 2>&1
  fi
}

# The name a server knows a model by.
served_name() { if [ "$1" = ollama ]; then printf '%s' "$2"; else printf '%s' "${2##*/}"; fi; }

server_label() { if [ "$1" = ollama ]; then printf 'Ollama'; else printf 'oMLX'; fi; }

# ------------------------------------------------------------------ questions

find_catalog
load_catalog "$CATALOG"

# index of the recommended model for a server: the first that fits, else the smallest
recommended_for() {
  local svc="$1" i smallest=-1
  for ((i = 0; i < ${#CAT_ID[@]}; i++)); do
    [ "${CAT_SVC[$i]}" = "$svc" ] || continue
    if [ "${CAT_RAM[$i]}" -le "$RAM_GB" ]; then echo "$i"; return; fi
    if [ "$smallest" -lt 0 ] || [ "${CAT_RAM[$i]}" -lt "${CAT_RAM[$smallest]}" ]; then smallest=$i; fi
  done
  echo "$smallest"
}

if [ "$LIST_ONLY" = 1 ]; then
  say "Models for this computer ($CHIP, $RAM_GB GB memory):"
  for svc in omlx ollama; do
    if [ "$svc" = omlx ] && [ "$OMLX_OK" = 0 ]; then continue; fi
    rec="$(recommended_for "$svc")"
    printf '\n%s%s%s\n' "$B" "$(server_label "$svc")" "$N"
    for ((i = 0; i < ${#CAT_ID[@]}; i++)); do
      [ "${CAT_SVC[$i]}" = "$svc" ] || continue
      tag=""
      if [ "$i" = "$rec" ]; then tag="  (recommended)"; fi
      if [ "${CAT_RAM[$i]}" -gt "$RAM_GB" ]; then tag="  (needs ${CAT_RAM[$i]} GB memory)"; fi
      printf '  %-18s %-20s %5s GB  %s%s\n' "${CAT_ID[$i]}" "${CAT_NAME[$i]}" "${CAT_GB[$i]}" "${CAT_NOTE[$i]}" "$tag"
    done
  done
  exit 0
fi

printf '\n%sopen-model-installer%s  local AI on your own computer\n' "$B" "$N"
printf '%s%s · %s GB memory · %s GB free disk · %s%s\n' "$D" "$CHIP" "$RAM_GB" "$FREE_GB" "$OS_NAME" "$N"
if [ "$DRY" = 1 ]; then printf '%sDry run: nothing will be installed or changed.%s\n' "$Y" "$N"; fi

if ! interactive && [ "$YES" = 0 ]; then
  if [ -z "$OPT_SERVER" ] || [ -z "$OPT_CLIENT" ] || [ -z "$OPT_MODELS" ]; then
    die "No terminal to ask questions in. Pass --yes, or --server, --client and --models."
  fi
fi

mark_installed() { if "$@"; then printf ' %s(already installed)%s' "$D" "$N"; fi; }

# 1. Model server
SERVER="$OPT_SERVER"
if [ -z "$SERVER" ]; then
  if interactive; then
    printf '\n%sWhich model server should run your models?%s\n\n' "$B" "$N"
    server_help
    printf '\n'
  fi
  if [ "$OMLX_OK" = 1 ]; then
    if interactive; then note "This is an Apple Silicon Mac on $OS_NAME, so oMLX is the recommended choice."; fi
    menu_one 0 \
      "oMLX    ${G}recommended for this Mac${N}$(mark_installed omlx_installed)" \
      "Ollama$(mark_installed ollama_installed)" \
      "Both"
    case "$MENU_RESULT" in 0) SERVER=omlx ;; 1) SERVER=ollama ;; *) SERVER=both ;; esac
  else
    SERVER=ollama
    if ! interactive; then :
    elif [ "$KIND" = apple ]; then note "This Mac is on $OS_NAME; oMLX needs macOS 15 or newer, so it will use Ollama."
    else note "This computer is not an Apple Silicon Mac, so it will use Ollama."; fi
  fi
fi
if [ "$OMLX_OK" = 0 ] && [ "$SERVER" != ollama ]; then
  die "oMLX needs an Apple Silicon Mac with macOS 15 or newer. Use --server ollama here."
fi
case "$SERVER" in
  both) SERVERS="omlx ollama" ;;
  *)    SERVERS="$SERVER" ;;
esac
PRIMARY="${SERVERS%% *}"

# 2. Client
CLIENT="$OPT_CLIENT"
if [ -z "$CLIENT" ]; then
  if interactive; then printf '\n%sWhich AI client do you want to use?%s\n' "$B" "$N"; fi
  menu_one 0 \
    "OpenCode      coding agent in your terminal$(mark_installed has opencode)" \
    "Codex         OpenAI's terminal coding agent, pointed at your local model$(mark_installed has codex)" \
    "Claude Code   Anthropic's terminal coding agent, pointed at your local model$(mark_installed has claude)" \
    "Just chat     a simple chat in the terminal, nothing extra to install"
  case "$MENU_RESULT" in 0) CLIENT=opencode ;; 1) CLIENT=codex ;; 2) CLIENT=claude ;; *) CLIENT=chat ;; esac
fi

client_label() {
  case "$1" in
    opencode) printf 'OpenCode' ;; codex) printf 'Codex' ;;
    claude) printf 'Claude Code' ;; *) printf 'Terminal chat' ;;
  esac
}

if [ "$OS" = linux ] && [ "$CLIENT" = codex ] && ! has codex && ! has npm; then
  die "Installing Codex on Linux needs Node.js (npm). Install Node.js first, or pick another client."
fi

# 3. Models
PICK_LABEL=() PICK_ON=() PICK_OFF=() PICK_IDX=()
build_model_menu() {
  local svc i rec label tag fits unfits
  for fits in 1 0; do          # models that fit this computer first, the rest after
    for svc in $SERVERS; do
      rec="$(recommended_for "$svc")"
      for ((i = 0; i < ${#CAT_ID[@]}; i++)); do
        [ "${CAT_SVC[$i]}" = "$svc" ] || continue
        unfits=0
        if [ "${CAT_RAM[$i]}" -gt "$RAM_GB" ] && [ "$i" != "$rec" ]; then unfits=1; fi
        if [ "$fits" = "$unfits" ]; then continue; fi
        label="$(printf '%-19s %5s GB  %s' "${CAT_NAME[$i]}" "${CAT_GB[$i]}" "${CAT_NOTE[$i]}")"
        if [ "$SERVER" = both ]; then label="$(printf '%-7s %s' "$(server_label "$svc")" "$label")"; fi
        tag=""
        if [ "$unfits" = 1 ]; then tag=" ${D}(needs ${CAT_RAM[$i]} GB memory)${N}"
        elif model_present "$svc" "${CAT_REF[$i]}"; then tag=" ${D}(already downloaded)${N}"
        elif [ "$i" = "$rec" ]; then tag=" ${G}(recommended)${N}"
        fi
        PICK_LABEL+=("$label$tag")
        PICK_OFF+=("$unfits")
        PICK_IDX+=("$i")
        if [ "$i" = "$rec" ] && [ "$svc" = "$PRIMARY" ]; then PICK_ON+=(1); else PICK_ON+=(0); fi
      done
    done
  done
}

CHOSEN=()   # indexes into the model list, in the order picked
if [ -n "$OPT_MODELS" ] && [ "$OPT_MODELS" != recommended ]; then
  OLD_IFS="$IFS"; IFS=','
  # shellcheck disable=SC2206
  WANT=($OPT_MODELS)
  IFS="$OLD_IFS"
  for want in "${WANT[@]}"; do
    want="$(trim "$want")"
    # "ollama:ID" or "omlx:ID" names the server; a bare ID means the main one.
    want_svc=""
    case "$want" in ollama:*|omlx:*) want_svc="${want%%:*}"; want="${want#*:}" ;; esac
    found=0
    for svc in $SERVERS; do
      if [ -n "$want_svc" ] && [ "$svc" != "$want_svc" ]; then continue; fi
      for ((i = 0; i < ${#CAT_ID[@]}; i++)); do
        if [ "${CAT_SVC[$i]}" = "$svc" ] && [ "${CAT_ID[$i]}" = "$want" ]; then CHOSEN+=("$i"); found=1; break 2; fi
      done
    done
    [ "$found" = 1 ] || die "No model called '$want' for $SERVER here. Run with --list-models to see the list."
  done
elif [ "$OPT_MODELS" = recommended ] || ! interactive; then
  CHOSEN+=("$(recommended_for "$PRIMARY")")
else
  build_model_menu
  printf '\n%sWhich models should be downloaded?%s\n' "$B" "$N"
  while true; do
    menu_many
    CHOSEN=()
    for ((p = 0; p < ${#PICK_IDX[@]}; p++)); do
      if [ "${PICK_ON[$p]}" = 1 ]; then CHOSEN+=("${PICK_IDX[$p]}"); fi
    done
    if [ "${#CHOSEN[@]}" -gt 0 ]; then break; fi
    printf '%s  Pick at least one model.%s\n' "$Y" "$N" >"$TTY"
  done
fi

for i in "${CHOSEN[@]}"; do
  if [ "${CAT_RAM[$i]}" -gt "$RAM_GB" ]; then
    warn "${CAT_NAME[$i]} is meant for ${CAT_RAM[$i]} GB of memory; this computer has $RAM_GB GB. It may be slow or fail to load."
  fi
done

# The model the launcher starts with: the first choice for the main server.
DEFAULT_IDX="${CHOSEN[0]}"
for i in "${CHOSEN[@]}"; do
  if [ "${CAT_SVC[$i]}" = "$PRIMARY" ]; then DEFAULT_IDX="$i"; break; fi
done
DEFAULT_SERVER="${CAT_SVC[$DEFAULT_IDX]}"
DEFAULT_MODEL="$(served_name "$DEFAULT_SERVER" "${CAT_REF[$DEFAULT_IDX]}")"

# ------------------------------------------------------------------ the plan

NEED_GB=0
PLAN_MODELS=()
for i in "${CHOSEN[@]}"; do
  if model_present "${CAT_SVC[$i]}" "${CAT_REF[$i]}"; then
    PLAN_MODELS+=("${CAT_NAME[$i]} on $(server_label "${CAT_SVC[$i]}") ${D}(already downloaded)${N}")
  else
    PLAN_MODELS+=("${CAT_NAME[$i]} on $(server_label "${CAT_SVC[$i]}"), ${CAT_GB[$i]} GB download")
    NEED_GB="$(awk -v a="$NEED_GB" -v b="${CAT_GB[$i]}" 'BEGIN {printf "%.1f", a + b}')"
  fi
done

status_of() { if "$@"; then printf 'already installed'; else printf 'will be installed'; fi; }

step "Here is the plan"
if [ "$OS" = mac ]; then
  if find_brew; then note "Homebrew        already installed"
  else note "Homebrew        will be installed (it installs everything else)"; fi
fi
for svc in $SERVERS; do
  if [ "$svc" = ollama ]; then note "Model server    Ollama, $(status_of ollama_installed)"
  else note "Model server    oMLX, $(status_of omlx_installed)"; fi
done
if [ "$CLIENT" = chat ]; then note "AI client       Terminal chat (built in)"
else note "AI client       $(client_label "$CLIENT"), $(status_of has "$CLIENT")"; fi
for line in "${PLAN_MODELS[@]}"; do note "Model           $line"; done
note "Disk            $NEED_GB GB to download, $FREE_GB GB free"
note "Command         $LAUNCHER_NAME  (starts $(client_label "$CLIENT") with $DEFAULT_MODEL)"

if awk -v need="$NEED_GB" -v free="$FREE_GB" 'BEGIN {exit !(need > 0 && need + 5 > free)}'; then
  die "Not enough free disk: $NEED_GB GB to download plus 5 GB of headroom, and $FREE_GB GB free."
fi

if [ "$DRY" = 0 ] && interactive; then
  printf '\n' >"$TTY"
  ask_yes_no "Go ahead?" y || { say "Nothing was changed."; exit 0; }
fi

# ------------------------------------------------------------------ installing

MANIFEST="$CONFIG_DIR/installed"
record() { # remember what this installer added, for uninstall.sh
  if [ "$DRY" = 1 ]; then return; fi
  mkdir -p "$CONFIG_DIR"
  touch "$MANIFEST"
  if ! grep -qxF "$*" "$MANIFEST"; then printf '%s\n' "$*" >>"$MANIFEST"; fi
}

# Leave the rest of the user's Homebrew packages alone while installing.
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1

brew_install() { # brew_install formula|cask NAME
  local kind="$1" name="$2"
  if [ "$kind" = cask ]; then run "$BREW" install --cask "$name"; else run "$BREW" install "$name"; fi
  record "$kind $name"
}

# Run a tool's own install script, fetched from its official address.
script_install() { # script_install NAME URL SHELL
  local name="$1" url="$2" shell="$3" script
  if [ "$DRY" = 1 ]; then
    note "${D}would run:${N} the official installer from $url"
    return
  fi
  script="$(curl -fsSL --max-time 60 "$url")" || die "Could not download the $name installer from $url."
  if have_tty; then "$shell" -c "$script" <"$TTY"; else "$shell" -c "$script"; fi
  record "script $name"
}

ensure_brew() {
  if [ "$OS" != mac ]; then return; fi
  step "Homebrew"
  if find_brew; then ok "Homebrew is installed"; return; fi
  note "Homebrew is the standard package manager for macOS. Its own installer"
  note "runs next and will ask for your Mac password."
  if [ "$DRY" = 1 ]; then
    note "${D}would run:${N} the official installer from https://brew.sh"
    BREW=/opt/homebrew/bin/brew
    return
  fi
  local script
  script="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" ||
    die "Could not download the Homebrew installer."
  if have_tty; then /bin/bash -c "$script" <"$TTY"; else NONINTERACTIVE=1 /bin/bash -c "$script"; fi
  find_brew || die "Homebrew did not install. See https://brew.sh and run this again."
  eval "$("$BREW" shellenv)"
  # New terminals need Homebrew on the PATH too; this is the line Homebrew itself recommends.
  local profile="$HOME/.zprofile"
  if [ "$BREW" = /opt/homebrew/bin/brew ] && ! grep -qF "brew shellenv" "$profile" 2>/dev/null; then
    # shellcheck disable=SC2016
    printf '\neval "$(%s shellenv)"\n' "$BREW" >>"$profile"
    record "profile $profile"
    note "Added Homebrew to $profile so new terminals can find it."
  fi
  record "homebrew"
  ok "Homebrew installed"
}

wait_for() { # wait_for SECONDS "message" command...
  local limit="$1" msg="$2" waited=0
  shift 2
  while ! "$@"; do
    if [ "$waited" -ge "$limit" ]; then printf '\n'; return 1; fi
    printf '\r  %s (%ds)' "$msg" "$waited"
    sleep 3
    waited=$((waited + 3))
  done
  if [ "$waited" -gt 0 ]; then printf '\r\033[K'; fi
}

# Start Ollama the way it was installed on this computer.
ollama_start() {
  if [ "$OS" = mac ] && [ -n "$BREW" ] && "$BREW" list --formula ollama >/dev/null 2>&1; then
    run "$BREW" services start ollama
  elif [ "$OS" = mac ] && [ -d /Applications/Ollama.app ]; then
    run open -a Ollama
  elif has systemctl && systemctl cat ollama.service >/dev/null 2>&1; then
    run sudo systemctl start ollama
  elif [ "$DRY" = 1 ]; then
    note "${D}would run:${N} ollama serve (in the background)"
  else
    mkdir -p "$CONFIG_DIR"
    nohup ollama serve >"$CONFIG_DIR/ollama.log" 2>&1 &
    echo $! >"$CONFIG_DIR/ollama.pid"
  fi
}

setup_ollama() {
  step "Ollama"
  if ollama_installed; then ok "Ollama is installed"
  elif [ "$OS" = mac ]; then brew_install formula ollama
  else
    note "Ollama's own installer runs next and may ask for your password."
    script_install ollama https://ollama.com/install.sh sh
  fi
  if ollama_up; then ok "Ollama is running"; return; fi
  ollama_start
  if [ "$DRY" = 1 ]; then return; fi
  wait_for 60 "Waiting for Ollama to start" ollama_up || die "Ollama did not start. Try running: ollama serve"
  ok "Ollama is running"
}

setup_omlx() {
  step "oMLX"
  if omlx_installed; then ok "oMLX is installed"; else brew_install cask omlx; fi
  if [ "$DRY" = 1 ]; then
    if ! omlx_configured; then note "${D}would wait:${N} for you to finish oMLX's first-run setup in its window"; fi
    return
  fi
  has jq || brew_install formula jq
  if ! omlx_configured; then
    note "oMLX has a short one-time setup in its own window. It is opening now."
    note "Finish it there; this installer continues by itself when it is done."
    open -a oMLX || die "Could not open oMLX. Open it from Applications and run this again."
    wait_for 1800 "Waiting for oMLX's setup to finish" omlx_configured ||
      die "oMLX was not set up. Open oMLX, finish its setup, then run this again."
  fi
  if ! omlx_up; then
    "$(omlx_cli)" start >/dev/null 2>&1 || open -a oMLX || true
    wait_for 120 "Waiting for oMLX to start" omlx_up || die "oMLX did not start. Open oMLX from Applications and run this again."
  fi
  ok "oMLX is running"
}

omlx_task_field() { # omlx_task_field REPO JQ_EXPRESSION: newest download task for a repo
  omlx_api GET /admin/api/hf/tasks | jq -r --arg r "$1" "[.tasks[]? | select(.repo_id == \$r)] | last | $2"
}

pull_omlx() {
  local ref="$1" settings="$2" name status line
  name="${ref##*/}"
  if [ "$DRY" = 1 ]; then
    note "${D}would download:${N} $ref through oMLX"
  else
    omlx_api POST /admin/api/hf/download "$(jq -cn --arg r "$ref" '{repo_id: $r}')" >/dev/null ||
      die "oMLX would not start downloading $ref."
    while true; do
      status="$(omlx_task_field "$ref" '.status // "unknown"')"
      case "$status" in
        completed) break ;;
        failed|cancelled|error)
          printf '\n'
          die "Downloading $ref failed: $(omlx_task_field "$ref" '.error // "no reason given"')" ;;
      esac
      line="$(omlx_task_field "$ref" '"\((.downloaded_size // 0) / 1e8 | floor / 10) of \((.total_size // 0) / 1e8 | floor / 10) GB, \((.speed_bps // 0) / 1e6 | floor) MB/s"')"
      printf '\r\033[K  %s' "$line"
      sleep 5
    done
    printf '\r\033[K'
    if ! wait_for 30 "Waiting for oMLX to list the model" model_present omlx "$ref"; then
      omlx_api POST /admin/api/reload >/dev/null 2>&1 || true
      wait_for 120 "Waiting for oMLX to list the model" model_present omlx "$ref" ||
        die "$ref downloaded, but oMLX does not list it. Restart oMLX and run this again."
    fi
  fi
  record "model omlx $ref"
  if [ "$settings" != "-" ] && [ -n "$settings" ]; then
    if [ "$DRY" = 1 ]; then
      note "${D}would apply:${N} settings $settings"
    elif jq -e . >/dev/null 2>&1 <<<"$settings"; then
      omlx_api PUT "/admin/api/models/$name/settings" "$settings" >/dev/null ||
        warn "Could not apply the recommended settings to $name."
    else
      warn "The settings for $name in the model list are not valid JSON; skipped."
    fi
  fi
}

pull_models() {
  local i svc ref
  step "Models"
  for i in "${CHOSEN[@]}"; do
    svc="${CAT_SVC[$i]}" ref="${CAT_REF[$i]}"
    if model_present "$svc" "$ref"; then ok "${CAT_NAME[$i]} is already downloaded"; continue; fi
    note "Downloading ${CAT_NAME[$i]} (${CAT_GB[$i]} GB) with $(server_label "$svc"). This can take a while."
    if [ "$svc" = ollama ]; then
      run ollama pull "$ref"
      record "model ollama $ref"
    else
      pull_omlx "$ref" "${CAT_SET[$i]}"
    fi
    if [ "$DRY" = 0 ]; then ok "${CAT_NAME[$i]} is ready"; fi
  done
}

setup_client() {
  step "$(client_label "$CLIENT")"
  if [ "$CLIENT" = chat ]; then ok "Terminal chat is built in"; return; fi
  if has "$CLIENT"; then ok "$(client_label "$CLIENT") is installed"; return; fi
  if [ "$OS" = mac ]; then
    case "$CLIENT" in
      opencode) brew_install formula opencode ;;
      codex)    brew_install cask codex ;;
      claude)   brew_install cask claude-code ;;
    esac
  else
    case "$CLIENT" in
      opencode) script_install opencode https://opencode.ai/install bash ;;
      claude)   script_install claude https://claude.ai/install.sh bash ;;
      codex)    run npm install -g @openai/codex; record "npm @openai/codex" ;;
    esac
  fi
}

write_launcher() {
  local dir="$BIN_DIR" target other
  step "The $LAUNCHER_NAME command"
  if [ -z "$dir" ]; then
    if [ "$OS" = mac ]; then dir="$("$BREW" --prefix 2>/dev/null || echo /opt/homebrew)/bin"
    else dir="$HOME/.local/bin"; fi
  fi
  target="$dir/$LAUNCHER_NAME"
  # Never replace somebody else's command of the same name.
  other="$(command -v "$LAUNCHER_NAME" 2>/dev/null || true)"
  if [ -e "$target" ]; then other="$target"; fi
  if [ -n "$other" ] && ! grep -q "open-model-installer launcher" "$other" 2>/dev/null; then
    warn "There is already a different '$LAUNCHER_NAME' command at $other, so this one is named 'local-ai'."
    LAUNCHER_NAME="local-ai"
    target="$dir/$LAUNCHER_NAME"
  fi
  if [ "$DRY" = 1 ]; then
    note "${D}would write:${N} $target and $CONFIG_DIR/config"
    return
  fi
  mkdir -p "$CONFIG_DIR" "$dir"
  {
    printf '# open-model-installer settings. Change the model with: %s use\n' "$LAUNCHER_NAME"
    printf 'SERVERS=%q\n' "$SERVERS"
    printf 'DEFAULT_SERVER=%q\n' "$DEFAULT_SERVER"
    printf 'DEFAULT_MODEL=%q\n' "$DEFAULT_MODEL"
    printf 'CLIENT=%q\n' "$CLIENT"
  } >"$CONFIG_DIR/config"
  launcher_script >"$target"
  chmod +x "$target"
  record "launcher $target"
  ok "Wrote $target"
  case ":$PATH:" in
    *":$dir:"*) ;;
    *) warn "$dir is not on your PATH yet. Add it, or open a new terminal window, to use '$LAUNCHER_NAME'." ;;
  esac
}

# The launcher is a separate small script; it reads the settings file above.
launcher_script() {
  cat <<'LAUNCHER'
#!/bin/bash
# open-model-installer launcher. Written by the open-model-installer; delete
# it (or run the project's uninstall.sh) to remove it.
set -euo pipefail

CONFIG_DIR="${OMI_CONFIG_DIR:-$HOME/.config/open-model-installer}"
CONFIG="$CONFIG_DIR/config"
OLLAMA_URL="http://127.0.0.1:11434"
OMLX_SETTINGS="$HOME/.omlx/settings.json"
ME="$(basename "$0")"
# Clients installed by their own scripts land in these folders.
PATH="$PATH:$HOME/.local/bin:$HOME/.opencode/bin"

[ -r "$CONFIG" ] || { echo "No settings found at $CONFIG. Run the open-model-installer again." >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONFIG"

die() { echo "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }

omlx_cli() { if has omlx; then command -v omlx; else printf '%s' "$HOME/.omlx/bin/omlx"; fi; }
omlx_port() { jq -r '.server.port // 8000' "$OMLX_SETTINGS" 2>/dev/null || echo 8000; }
omlx_key() { jq -r '.auth.api_key // empty' "$OMLX_SETTINGS" 2>/dev/null || true; }
omlx_up() { curl -fsS --max-time 3 "http://127.0.0.1:$(omlx_port)/health" >/dev/null 2>&1; }
ollama_up() { curl -fsS --max-time 3 "$OLLAMA_URL/api/version" >/dev/null 2>&1; }
is_up() { if [ "$1" = ollama ]; then ollama_up; else omlx_up; fi; }

omlx_get() { printf 'Authorization: Bearer %s\n' "$(omlx_key)" | curl -fsS --max-time 30 -H @- "http://127.0.0.1:$(omlx_port)$1"; }

# Ollama is started and stopped the way it was installed on this computer.
ollama_start() {
  if has brew && brew list --formula ollama >/dev/null 2>&1; then brew services start ollama >/dev/null
  elif [ -d /Applications/Ollama.app ]; then open -a Ollama
  elif has systemctl && systemctl cat ollama.service >/dev/null 2>&1; then sudo systemctl start ollama
  else
    nohup ollama serve >"$CONFIG_DIR/ollama.log" 2>&1 &
    echo $! >"$CONFIG_DIR/ollama.pid"
  fi
}

ollama_stop() {
  if has brew && brew list --formula ollama >/dev/null 2>&1; then brew services stop ollama >/dev/null 2>&1 || true
  elif [ -d /Applications/Ollama.app ]; then osascript -e 'quit app "Ollama"' >/dev/null 2>&1 || true
  elif has systemctl && systemctl cat ollama.service >/dev/null 2>&1; then sudo systemctl stop ollama
  elif [ -r "$CONFIG_DIR/ollama.pid" ]; then
    kill "$(cat "$CONFIG_DIR/ollama.pid")" 2>/dev/null || true
    rm -f "$CONFIG_DIR/ollama.pid"
  fi
}

start_server() {
  local svc="$1" waited=0
  if is_up "$svc"; then return; fi
  echo "Starting $svc..."
  if [ "$svc" = ollama ]; then ollama_start
  else "$(omlx_cli)" start >/dev/null 2>&1 || open -a oMLX
  fi
  while ! is_up "$svc"; do
    [ "$waited" -lt 120 ] || die "$svc did not start."
    sleep 2
    waited=$((waited + 2))
  done
}

stop_server() {
  if [ "$1" = ollama ]; then ollama_stop
  else "$(omlx_cli)" stop >/dev/null 2>&1 || true
  fi
}

list_models() { # prints "server model" lines for everything downloaded
  local svc
  for svc in $SERVERS; do
    is_up "$svc" || continue
    if [ "$svc" = ollama ]; then
      ollama list 2>/dev/null | awk 'NR > 1 {print "ollama " $1}'
    else
      omlx_get /v1/models | jq -r '.data[]?.id | "omlx \(.)"'
    fi
  done
}

# A plain chat with an oMLX model, kept in the terminal.
omlx_chat() {
  local model="$1" history='[]' line body out
  out="$(mktemp "${TMPDIR:-/tmp}/open-model-installer.XXXXXX")"
  # shellcheck disable=SC2064
  trap "rm -f '$out'" EXIT
  echo "Chatting with $model. Type /bye to leave."
  while true; do
    printf '\n> '
    IFS= read -r line || break
    case "$line" in /bye|/exit|/quit) break ;; "") continue ;; esac
    history="$(jq -c --arg t "$line" '. + [{role: "user", content: $t}]' <<<"$history")"
    body="$(jq -cn --arg m "$model" --argjson h "$history" '{model: $m, messages: $h, stream: true}')"
    : >"$out"
    printf '\n'
    printf 'Authorization: Bearer %s\n' "$(omlx_key)" |
      curl -sN --max-time 3600 -H @- -H "Content-Type: application/json" --data "$body" \
        "http://127.0.0.1:$(omlx_port)/v1/chat/completions" |
      sed -n 's/^data: //p' |
      jq --unbuffered -Rrj 'fromjson? | .choices[0]?.delta?.content? // empty' |
      tee "$out" || true
    printf '\n'
    if [ ! -s "$out" ]; then echo "(no reply; the model may still be loading, so try again)"; fi
    history="$(jq -c --rawfile t "$out" '. + [{role: "assistant", content: $t}]' <<<"$history")"
  done
}

chat() {
  start_server "$DEFAULT_SERVER"
  if [ "$DEFAULT_SERVER" = ollama ]; then exec ollama run "$DEFAULT_MODEL"; fi
  omlx_chat "$DEFAULT_MODEL"
}

launch() {
  if [ "$CLIENT" = chat ]; then chat; return; fi
  has "$CLIENT" || die "$CLIENT is not installed. Run the open-model-installer again."
  start_server "$DEFAULT_SERVER"
  if [ "$DEFAULT_SERVER" = ollama ]; then exec ollama launch "$CLIENT" --model "$DEFAULT_MODEL"; fi
  exec "$(omlx_cli)" launch "$CLIENT" --model "$DEFAULT_MODEL"
}

status() {
  local svc
  for svc in $SERVERS; do
    if is_up "$svc"; then echo "$svc: running"; else echo "$svc: stopped"; fi
  done
  echo "client: $CLIENT"
  echo "model:  $DEFAULT_MODEL ($DEFAULT_SERVER)"
}

use() {
  local lines=() line n="" i=0 svc model
  for svc in $SERVERS; do start_server "$svc"; done
  while IFS= read -r line; do lines+=("$line"); done < <(list_models)
  [ "${#lines[@]}" -gt 0 ] || die "No models are downloaded."
  if [ $# -ge 1 ]; then
    for line in "${lines[@]}"; do
      i=$((i + 1))
      if [ "${line#* }" = "$1" ]; then n=$i; fi
    done
    [ -n "$n" ] || die "No downloaded model is called '$1'. See: $ME models"
  else
    for line in "${lines[@]}"; do i=$((i + 1)); printf '  %d) %s  (%s)\n' "$i" "${line#* }" "${line%% *}"; done
    printf 'Number: '
    IFS= read -r n
    case "$n" in ""|*[!0-9]*) die "Not a number." ;; esac
    if [ "$n" -lt 1 ] || [ "$n" -gt "${#lines[@]}" ]; then die "Out of range."; fi
  fi
  line="${lines[$((n - 1))]}"
  svc="${line%% *}" model="${line#* }"
  {
    printf '# open-model-installer settings. Change the model with: %s use\n' "$ME"
    printf 'SERVERS=%q\n' "$SERVERS"
    printf 'DEFAULT_SERVER=%q\n' "$svc"
    printf 'DEFAULT_MODEL=%q\n' "$model"
    printf 'CLIENT=%q\n' "$CLIENT"
  } >"$CONFIG"
  echo "Now using $model on $svc."
}

case "${1:-}" in
  "")       launch ;;
  chat)     chat ;;
  status)   status ;;
  start)    for s in $SERVERS; do start_server "$s"; done; status ;;
  stop)     for s in $SERVERS; do stop_server "$s"; done; echo "Stopped." ;;
  models)   for s in $SERVERS; do start_server "$s"; done; list_models | awk '{print $2 "  (" $1 ")"}' ;;
  use)      shift; use "$@" ;;
  help|-h|--help)
    cat <<EOF
$ME            start $CLIENT with $DEFAULT_MODEL
$ME chat       plain chat in the terminal
$ME status     what is running
$ME start      start the model server
$ME stop       stop the model server (frees its memory)
$ME models     list downloaded models
$ME use [M]    switch the model that $ME starts with
EOF
    ;;
  *) die "Unknown command '$1'. Try: $ME help" ;;
esac
LAUNCHER
}

smoke_test() {
  local reply="" body
  if [ "$SMOKE" = 0 ] || [ "$DRY" = 1 ]; then return; fi
  step "Checking that the model answers"
  note "Loading $DEFAULT_MODEL for the first time can take a minute."
  if [ "$DEFAULT_SERVER" = ollama ]; then
    reply="$(ollama run "$DEFAULT_MODEL" --hidethinking "Reply with one short friendly sentence." 2>/dev/null ||
      ollama run "$DEFAULT_MODEL" "Reply with one short friendly sentence." 2>/dev/null || true)"
  else
    body="$(jq -cn --arg m "$DEFAULT_MODEL" '{model: $m, max_tokens: 800, messages: [{role: "user", content: "Reply with one short friendly sentence."}]}')"
    reply="$(printf 'Authorization: Bearer %s\n' "$(omlx_key)" |
      curl -fsS --max-time 900 -H @- -H "Content-Type: application/json" --data "$body" \
        "http://127.0.0.1:$(omlx_port)/v1/chat/completions" 2>/dev/null |
      jq -r '.choices[0].message.content // empty' 2>/dev/null || true)"
  fi
  reply="$(trim "$(printf '%s' "$reply" | tr '\n' ' ' | cut -c1-200)")"
  if [ -n "$reply" ]; then ok "It said: $reply"
  else warn "The model did not answer this time. Try '$LAUNCHER_NAME chat' in a minute."; fi
}

ensure_brew
for svc in $SERVERS; do
  if [ "$svc" = ollama ]; then setup_ollama; else setup_omlx; fi
done
pull_models
setup_client
write_launcher
smoke_test

if [ "$DRY" = 1 ]; then
  printf '\n%sDry run finished. Nothing was changed.%s\n' "$B" "$N"
  exit 0
fi

printf '\n%s%sAll set.%s\n\n' "$G" "$B" "$N"
printf '  %s%-14s%s start %s with %s\n' "$B" "$LAUNCHER_NAME" "$N" "$(client_label "$CLIENT")" "$DEFAULT_MODEL"
printf '  %s%-14s%s plain chat in the terminal\n' "$B" "$LAUNCHER_NAME chat" "$N"
printf '  %s%-14s%s stop the model server and free its memory\n' "$B" "$LAUNCHER_NAME stop" "$N"
printf '  %s%-14s%s everything else\n\n' "$B" "$LAUNCHER_NAME help" "$N"

}
