#!/usr/bin/env bash
# Saves a Stream Video API secret into Supabase secrets straight from the
# clipboard, so the secret is never typed, printed or pasted anywhere.
#
# Usage: click the copy icon next to "Secret" in the Stream dashboard
# (API keys page of the matching app), then run:
#   bash tool/set_stream_secret.sh staging   # app "Silarah Staging"
#   bash tool/set_stream_secret.sh prod      # app "Silarah"
set -euo pipefail

case "${1:-}" in
  staging) ref="ykmgkrveucslglxvcyss"; key="zfhaupt7tzj4"; app="Silarah Staging" ;;
  prod)    ref="jukpscfxzwttgtxvrbmj"; key="nsuewvp5yjs3"; app="Silarah" ;;
  *) echo "Say which one: staging or prod."; exit 1 ;;
esac

secret="$(powershell.exe -NoProfile -Command Get-Clipboard | tr -d '\r\n[:space:]')"
if [[ ! "$secret" =~ ^[A-Za-z0-9]{30,128}$ ]]; then
  echo "The clipboard doesn't hold a Stream secret."
  echo "In Stream, open app \"$app\" > API keys, click the copy icon next to Secret, then run this again."
  exit 1
fi
if [[ "$secret" == "$key" ]]; then
  echo "That's the API key, not the Secret. Copy the Secret (the hidden one) and run this again."
  exit 1
fi

"$HOME/.local/bin/supabase.exe" secrets set \
  "STREAM_API_KEY=$key" "STREAM_API_SECRET=$secret" --remote="$ref" --yes < /dev/null
unset secret
powershell.exe -NoProfile -Command "Set-Clipboard -Value ' '" > /dev/null 2>&1 || true

names="$("$HOME/.local/bin/supabase.exe" secrets list --remote="$ref" 2>/dev/null | grep -oE 'STREAM_API_(KEY|SECRET)' | sort -u | tr '\n' ' ')"
if [[ "$names" == *STREAM_API_KEY*STREAM_API_SECRET* ]]; then
  echo "Done: the Stream secret for \"$app\" is saved in Supabase. Clipboard cleared."
else
  echo "Saving may have failed: Supabase doesn't list both Stream secrets yet. Tell Claude."
  exit 1
fi
