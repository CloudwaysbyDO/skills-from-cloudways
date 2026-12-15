#!/usr/bin/env bash
# Local half of the SFTP access step. The Cloudways side (create credential, attach key, enable SSH, allowlist
# the IP) is done through the Cloudways MCP, see references/access-checklist.md check 3.
#
#   sftp-access.sh keygen  <alias>                          create ~/.ssh/<alias>_ed25519 (no overwrite), print the public key
#   sftp-access.sh config  <alias> <host> <user>            add a Host entry to ~/.ssh/config (once)
#   sftp-access.sh myip                                      print this machine's public IP (for the allowlist)
#   sftp-access.sh test    <alias>                           sftp BatchMode: list the app root and public_html
#   sftp-access.sh pull    <alias> <dest-dir>                download public_html/wp-content/uploads into <dest-dir>
#
# Never prints passwords. Key-only access. Exit codes: 0 ok, 1 failed, 2 usage.
set -u
cmd="${1:-}"; alias_="${2:-}"
need() { [ -n "${1:-}" ] || { sed -n '2,12p' "$0"; exit 2; }; }
case "$cmd" in
  keygen)
    need "$alias_"; mkdir -p ~/.ssh && chmod 700 ~/.ssh
    k=~/.ssh/${alias_}_ed25519
    [ -f "$k" ] || ssh-keygen -t ed25519 -N "" -C "agent-$alias_" -f "$k" -q || exit 1
    cat "$k.pub" ;;
  config)
    need "$alias_"; host="${3:-}"; user="${4:-}"; need "$host"; need "$user"
    touch ~/.ssh/config && chmod 600 ~/.ssh/config
    grep -q "^Host $alias_\$" ~/.ssh/config || printf '\nHost %s\n  HostName %s\n  User %s\n  IdentityFile ~/.ssh/%s_ed25519\n  IdentitiesOnly yes\n  StrictHostKeyChecking accept-new\n' "$alias_" "$host" "$user" "$alias_" >> ~/.ssh/config
    echo "ssh alias $alias_ ready" ;;
  myip)
    curl -s -m 15 https://api.ipify.org || curl -s -m 15 https://ifconfig.me; echo ;;
  test)
    need "$alias_"
    out=$(printf 'ls\nls public_html\n' | timeout 60 sftp -o BatchMode=yes -o ConnectTimeout=20 -b - "$alias_" 2>&1); rc=$?
    echo "$out" | head -12
    if [ $rc -ne 0 ] || ! echo "$out" | grep -q public_html; then
      echo "SFTP FAILED (exit $rc). Port 22 timeout = IP not allowlisted (see access-checklist.md). Permission denied = key not attached." >&2; exit 1
    fi
    echo "SFTP OK" ;;
  pull)
    need "$alias_"; dest="${3:-}"; need "$dest"; mkdir -p "$dest"
    printf 'lcd %s\nget -r public_html/wp-content/uploads .\n' "$dest" | timeout 900 sftp -o BatchMode=yes -b - "$alias_" 2>&1 | tail -3
    n=$(find "$dest/uploads" -type f 2>/dev/null | wc -l); echo "pulled $n files into $dest/uploads"
    [ "$n" -gt 0 ] || exit 1 ;;
  *) need ""; ;;
esac
