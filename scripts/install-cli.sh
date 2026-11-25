#!/bin/zsh
set -euo pipefail
app_path="${1:-${0:A:h:h}/build/Cove.app}"
app_path="${app_path:A}"
launcher_path="$app_path/Contents/Resources/cove"
destination="${COVE_CLI_DIRECTORY:-$HOME/.local/bin}/cove"
if [[ ! -x "$launcher_path" ]]; then
  print -u2 "Build Cove.app first: $launcher_path"
  exit 1
fi
if [[ -e "$destination" || -L "$destination" ]]; then
  if [[ -L "$destination" && "${destination:A}" == "$launcher_path" ]]; then
    print "Already installed: $destination"
    exit 0
  fi
  print -u2 "Not replaced: $destination already exists."
  exit 1
fi
mkdir -p "${destination:h}"
ln -s "$launcher_path" "$destination"
print "Installed: $destination"
