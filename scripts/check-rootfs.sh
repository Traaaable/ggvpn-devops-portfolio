#!/bin/sh
# Run inside the web container via stdin. A non-root user may get EACCES
# even on a writable root filesystem, so inspect the mount flags directly.
set -eu
awk '
  $5 == "/" && $6 ~ /(^|,)ro(,|$)/ { readonly_root = 1 }
  END { exit !readonly_root }
' /proc/self/mountinfo || {
  echo "ERROR: could not verify a read-only mount at /" >&2
  exit 1
}
probe=$(mktemp /tmp/ggvpn-check.XXXXXX)
rm -f "$probe"
echo "PASS: read-only root mount and writable /tmp."
