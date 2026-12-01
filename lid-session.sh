#!/usr/bin/bash
# Worker supervised by systemd-inhibit. State lives only for this session.
set -o pipefail
shopt -s nullglob
export LC_ALL=C

declare -A lights=() muted=()
lid=
login=org.freedesktop.login1
manager=/org/freedesktop/login1

system_bus() {
  /usr/bin/busctl --system --timeout=1s --allow-interactive-authorization=no "$@" 2>/dev/null
}

set_light() {
  system_bus call "$login" "$manager/session/auto" "$login.Session" \
    SetBrightness ssu leds "$1" "$2" >/dev/null
}

pulse() {
  [[ -n ${XDG_RUNTIME_DIR:-} ]] || return 1
  /usr/bin/timeout -k 1s 1s /usr/bin/pactl \
    --server="unix:$XDG_RUNTIME_DIR/pulse/native" "$@" 2>/dev/null
}

apply_actions() {
  local path key level sinks sink failed=0 count=0
  for path in /sys/class/leds/*:kbd_backlight; do
    (( ++count <= 8 )) || { failed=1; break; }
    key=${path##*/}
    [[ $key =~ ^[a-zA-Z0-9_.:-]{1,128}$ ]] || { failed=1; continue; }
    [[ -z ${lights[$key]+saved} ]] || continue
    if ! IFS= read -r -n 11 level <"$path/brightness" || [[ ! $level =~ ^[0-9]{1,9}$ ]]; then
      failed=1
    elif [[ $level != 0 ]]; then
      if ((${#lights[@]} < 8)); then
        lights[$key]=$level
        if ! set_light "$key" 0; then
          unset 'lights[$key]'
          failed=1
        fi
      else
        failed=1
      fi
    fi
  done

  # Take one bounded snapshot. A device name, unlike its default alias, still
  # identifies the same output after the user changes the default.
  if sinks=$(pulse --format=json list sinks | /usr/bin/head -c 131073 \
    | /usr/bin/jq -Rrs '
      if utf8bytelength > 131072 then error("oversized sink list") else fromjson end
      | if type != "array" or length > 16 then error("invalid sink list") else .[] end
      | select(.mute == false)
      | .name | if type == "string" and test("\\A[a-zA-Z0-9_][a-zA-Z0-9_.:-]{0,127}\\z")
                then . else error("invalid sink name") end
    ' 2>/dev/null); then
    while IFS= read -r sink; do
      [[ -n $sink && -z ${muted[$sink]+saved} ]] || continue
      if ((${#muted[@]} < 16)); then
        muted[$sink]=1
        if ! pulse set-sink-mute "$sink" 1 >/dev/null; then
          unset 'muted[$sink]'
          failed=1
        fi
      else
        failed=1
      fi
    done <<<"$sinks"
  else
    failed=1
  fi
  (( !failed )) || printf '%s\n' apply-failed
}

restore_actions() {
  local key level failed=0
  for key in "${!lights[@]}"; do
    if IFS= read -r -n 11 level <"/sys/class/leds/$key/brightness" \
      && [[ $level =~ ^[0-9]{1,9}$ ]] \
      && { [[ $level != 0 ]] || set_light "$key" "${lights[$key]}"; }; then
      unset 'lights[$key]'
    else
      failed=1
    fi
  done
  for key in "${!muted[@]}"; do
    if pulse set-sink-mute "$key" 0 >/dev/null; then
      unset 'muted[$key]'
    else
      failed=1
    fi
  done
  (( !failed )) || printf '%s\n' restore-failed
}

sync_lid() {
  local state
  if ! state=$(system_bus get-property "$login" "$manager" "$login.Manager" LidClosed \
    | /usr/bin/head -c 32); then
    printf '%s\n' apply-failed
  elif [[ $state == "b true" && $lid != closed ]]; then
    lid=closed
    apply_actions
  elif [[ $state == "b false" ]]; then
    lid=open
    restore_actions
  elif [[ $state != "b true" ]]; then
    printf '%s\n' apply-failed
  fi
  printf '%s\n' synced
}

# EOF also covers shell restarts. TERM covers an inhibitor whose parent died;
# a closed stdout must not interrupt restoration.
trap '' PIPE
trap restore_actions EXIT
trap 'exit 0' TERM INT HUP
printf '%s\n' ready
while IFS= read -r -n 5 request; do
  [[ $request == sync ]] && sync_lid
done
