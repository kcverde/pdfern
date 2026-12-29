# Source once per script (or subshell), after setting -euo pipefail.
temp_root="${TMPDIR:-/tmp}"
[[ "$temp_root" = /* ]] || { echo "TMPDIR must be absolute" >&2; exit 1; }
run="$(mktemp -d "${temp_root%/}/pdfern.XXXXXX")"
mountpoint=""

detach_image() {
  # The trap is armed before attach, including if attach is interrupted.
  if [[ -n "$mountpoint" && -d "$mountpoint" ]] &&
     [[ "$(stat -f %d "$mountpoint")" != "$(stat -f %d "$run")" ]]; then
    hdiutil detach "$mountpoint" || hdiutil detach -force "$mountpoint" || {
      echo "Could not detach $mountpoint. Leaving the mount directory intact." >&2
      exit 1
    }
  fi
  mountpoint=""
}

cleanup() {
  local exit_code=$?
  trap '' HUP INT TERM
  cd / || exit 1
  detach_image
  rm -rf "$run" || exit 1
  exit "$exit_code"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
