#!/bin/bash
# AfterInstall: publish a complete staging directory over the live web root.
set -euo pipefail

INCOMING="/opt/siddesha-pip/incoming"
LIVE="/usr/share/nginx/html"
NEXT="/usr/share/nginx/html.next"
PREVIOUS="/usr/share/nginx/html.previous"
required="index.html style.css app.js version.json"

for file in $required; do
  if [[ ! -f "${INCOMING}/${file}" ]]; then
    echo "ERROR: ${INCOMING}/${file} is missing. The live web root was not changed." >&2
    exit 1
  fi
done

rm -rf "$NEXT"
mkdir -p "$NEXT"
cp -a "${INCOMING}/." "$NEXT/"
chown -R nginx:nginx "$NEXT"
find "$NEXT" -type d -exec chmod 755 {} \;
find "$NEXT" -type f -exec chmod 644 {} \;

if [[ -d "$LIVE" ]]; then
  rm -rf "$PREVIOUS"
  mv "$LIVE" "$PREVIOUS"
fi

if ! mv "$NEXT" "$LIVE"; then
  echo "ERROR: the new web root could not be moved into place." >&2
  if [[ -d "$PREVIOUS" && ! -d "$LIVE" ]]; then
    mv "$PREVIOUS" "$LIVE"
  fi
  exit 1
fi

if command -v restorecon >/dev/null 2>&1; then
  restorecon -Rv "$LIVE"
fi

echo "Published a complete web root. The previous tree is ${PREVIOUS}."
