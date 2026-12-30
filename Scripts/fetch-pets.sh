#!/bin/bash
# Noncommercial fan art. See Resources/Pets/NOTICE.md before distribution.
set -euo pipefail
cd "$(dirname "$0")/../Resources/Pets"
revision=fdd821feb49b294ea8abe42c9cf41e6c52e3aacf
manifest=../../Scripts/pets.sha256
trap 'rm -f .pet-download' EXIT
while read -r digest file; do
  [[ "$file" =~ ^[a-z]+-(standard|chibi)\.webp$ ]] || exit 1
  if [[ -f "$file" ]] && echo "$digest  $file" | shasum -a 256 -c - >/dev/null 2>&1; then continue; fi
  curl -fsSL --proto '=https' --retry 4 --max-time 90 "https://raw.githubusercontent.com/savanna0425/llm-pet/$revision/pets/$(basename "$file" .webp)/spritesheet.webp" -o .pet-download
  echo "$digest  .pet-download" | shasum -a 256 -c -
  mv .pet-download "$file"
done < "$manifest"
shasum -a 256 -c "$manifest"
