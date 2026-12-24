#!/bin/bash
#
# Checks that every model in models.conf still exists where it is downloaded
# from: the Ollama library for Ollama tags, Hugging Face for oMLX repositories.
# Run it before changing the list, and from time to time, because models get
# renamed and removed.
#
#   scripts/check-catalog.sh [path/to/models.conf]

set -euo pipefail

FILE="${1:-$(cd "$(dirname "$0")/.." && pwd)/models.conf}"
[ -r "$FILE" ] || { echo "Cannot read $FILE" >&2; exit 1; }

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

bad=0
while IFS= read -r line || [ -n "$line" ]; do
  line="$(trim "$line")"
  case "$line" in ""|"#"*) continue ;; esac
  IFS='|' read -r id svc ref _ <<<"$line"
  id="$(trim "$id")" svc="$(trim "$svc")" ref="$(trim "$ref")"
  if [ "$svc" = ollama ]; then
    name="${ref%%:*}" tag="${ref#*:}"
    if [ "$tag" = "$ref" ]; then tag=latest; fi
    url="https://registry.ollama.ai/v2/library/$name/manifests/$tag"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 \
      -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' "$url")"
  else
    url="https://huggingface.co/api/models/$ref"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "$url")"
  fi
  if [ "$code" = 200 ]; then
    printf 'ok       %-7s %-18s %s\n' "$svc" "$id" "$ref"
  else
    printf 'MISSING  %-7s %-18s %s (HTTP %s)\n' "$svc" "$id" "$ref" "$code"
    bad=$((bad + 1))
  fi
done <"$FILE"

if [ "$bad" -gt 0 ]; then
  echo "$bad model(s) could not be found."
  exit 1
fi
echo "Every model in the list exists."
