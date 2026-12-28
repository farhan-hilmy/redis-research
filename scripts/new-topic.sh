#!/usr/bin/env bash
# Create a new topic from topics/_template.
#
# Usage: scripts/new-topic.sh <name> ["Optional Title"]
#   <name>  folder name: lowercase letters, digits and hyphens (e.g. "persistence")
#
# Sets the page title and today's date. Refuses to overwrite an existing topic.
set -euo pipefail

usage() { echo "Usage: $0 <name> [\"Title\"]" >&2; exit 2; }
fail()  { echo "ERROR: $*" >&2; exit 1; }

name="${1:-}"
[[ -n "$name" ]] || usage
[[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] \
  || fail "name must use lowercase letters, digits and hyphens, e.g. 'persistence' (got '$name')"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
template="$root/topics/_template"
dest="$root/topics/$name"

[[ -d "$template" ]] || fail "template not found: $template"
[[ ! -e "$dest" ]] || fail "topic '$name' already exists at topics/$name; nothing was changed"

# Default title: "my-topic" -> "My Topic"
title="${2:-$(echo "$name" | sed -E 's/-/ /g; s/(^| )([a-z])/\1\u\2/g')}"
today="$(date +%Y-%m-%d)"

# Copy to a temporary folder first so a failure never leaves half a topic.
tmp="$root/topics/.new-$name.$$"
trap 'rm -rf "$tmp"' EXIT
cp -R "$template" "$tmp"
find "$tmp/results" -type f ! -name .gitkeep -delete

# Escape characters that are special in a sed replacement.
esc_title="$(printf '%s' "$title" | sed -e 's/[\/&|]/\\&/g' -e 's/"/\\\\"/g')"
sed -i -e "s|__TITLE__|$esc_title|" -e "s|__DATE__|$today|" "$tmp/index.qmd"
chmod +x "$tmp/run.sh"

mv "$tmp" "$dest"
trap - EXIT

echo "Created topics/$name  (title: \"$title\", date: $today, status: planned)"
echo "Next: edit topics/$name/docker-compose.yml, run.sh and index.qmd, then:"
echo "  cd topics/$name && ./run.sh up && ./run.sh bench && ./run.sh down"
