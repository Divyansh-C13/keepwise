#!/bin/zsh
# Verifies every configured account's stored key can reach the Gemini API. Never prints or exposes keys in argv.
set -euo pipefail
app_cfg="$HOME/Library/Application Support/Keepwise/config.json"
# Libraries from before the rename (PhotoSense) are used where they exist.
[[ -f "$app_cfg" ]] || app_cfg="$HOME/Library/Application Support/PhotoSense/config.json"
legacy_cfg="$HOME/Keepwise/config/accounts.json"

ids=($(python3 - "$app_cfg" "$legacy_cfg" <<'PY'
import json, os, sys
for path in sys.argv[1:]:
    if os.path.exists(path):
        try:
            data = json.load(open(path))
            accts = data.get("accounts", [])
            if accts:
                for a in accts:
                    if isinstance(a, dict) and a.get("id"):
                        print(a["id"])
                sys.exit(0)
        except Exception:
            pass
PY
))

if [[ ${#ids[@]} -eq 0 ]]; then
  print "No Gemini accounts configured in $app_cfg (or $legacy_cfg)."
  exit 0
fi

for id in "${ids[@]}"; do
  key=$(security find-generic-password -s Keepwise.gemini -a "$id" -w 2>/dev/null || security find-generic-password -s PhotoSense.gemini -a "$id" -w 2>/dev/null || true)
  if [[ -z "$key" ]]; then print "$id: no key in Keychain yet"; continue; fi
  tmp=$(mktemp)
  # Pass API key via curl config on stdin (-K -) so it never appears in process arguments.
  code=$(printf 'header = "x-goog-api-key: %s"\n' "$key" | curl -s -K - -o "$tmp" -w '%{http_code}' "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000" || true)
  n=$(python3 -c "import json,sys;print(len(json.load(open(sys.argv[1])).get('models',[])))" "$tmp" 2>/dev/null || echo 0)
  print "$id: HTTP ${code:-000}, ${n:-0} models visible"
  rm -f "$tmp"; unset key
done
