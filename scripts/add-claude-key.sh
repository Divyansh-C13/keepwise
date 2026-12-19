#!/bin/zsh
# Usage: add-claude-key.sh   (then paste your Anthropic API key when asked; it is not echoed or saved in shell history)
# Get a key at https://platform.claude.com/settings/keys (Claude Console account; needs credit on the account).
set -e
print -n "Paste your Anthropic API key: "
read -rs key; print
key="${key//[[:space:]]/}"   # strip spaces/newlines from the paste
if [[ ${#key} -lt 40 || "$key" != sk-ant-* ]]; then
  print "That doesn't look like an Anthropic key (expected it to start with 'sk-ant-'). Nothing saved."; unset key; exit 1
fi
security delete-generic-password -s Keepwise.anthropic -a default >/dev/null 2>&1 || true
# The key goes to `security` on stdin (-w as the last argument), so it never appears in a process list.
print -r -- "$key"$'\n'"$key" | security add-generic-password -s Keepwise.anthropic -a default -l "Keepwise Claude key" -w
unset key
print "Saved to Keychain (Keepwise.anthropic). In Keepwise: Settings → AI → Provider: Claude."
