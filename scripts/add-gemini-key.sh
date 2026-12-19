#!/bin/zsh
# Usage: add-gemini-key.sh acct1   (then paste the key when asked; it is not echoed or saved in shell history)
set -e
id="${1:?usage: add-gemini-key.sh <acct1|acct2|...>}"
print -n "Paste the Gemini API key for $id: "
read -rs key; print
key="${key//[[:space:]]/}"   # strip spaces/newlines from the paste
if [[ ${#key} -lt 30 || ! ( "$key" == AIza* || "$key" == AQ.* ) ]]; then
  print "That doesn't look like a Gemini key (expected it to start with 'AQ.' or 'AIza'). Nothing saved."; unset key; exit 1
fi
security delete-generic-password -s Keepwise.gemini -a "$id" >/dev/null 2>&1 || true
# Pass the key on stdin (-w as final flag) so it never appears in the process list.
print -r -- "$key"$'\n'"$key" | security add-generic-password -s Keepwise.gemini -a "$id" -l "Keepwise Gemini key ($id)" -w
unset key
print "Saved $id to Keychain."
