# Fast Lid guide

Fast Lid is an Omarchy bar toggle for keeping a laptop awake while its lid is
closed or it is otherwise idle. It is especially useful for leaving long-running
AI coding agents and terminal sessions working unattended.

## How it works

When enabled, the shared plugin service runs `systemd-inhibit` with a block lock
for `handle-lid-switch:idle`. Disabling the toggle releases the lock. The
service owns the process, so a shell restart, plugin disable, or removal ends
the hold and restores normal logind behavior.

The inhibit does not cover explicit sleep or shutdown. It does not prevent a
critical-battery action. It does not change logind, Hyprland, or other user
configuration.

When the lid is closed during a hold, Fast Lid turns off Linux keyboard
backlights (`*:kbd_backlight`) that logind can control and mutes the audio
outputs currently connected through PipeWire's PulseAudio server. It does not
touch microphones, volume levels, outputs that were already muted, or outputs
connected after the lid closed. The built-in screen and lock behavior remain
under Omarchy's control.

Fast Lid restores the devices it changed on lid open or when the hold ends,
including on a normal plugin unload. An output that disconnects before
restoration can only be restored if it is available at a later restore attempt
during the same hold; otherwise check its mute setting after reconnecting.
Recovery is best effort: a forcibly killed worker loses its in-memory snapshot.

## Bar control

- Solid laptop icon: hold enabled.
- Slashed laptop icon: hold disabled.
- Right-click either icon on any bar surface to toggle the hold and show the
  duration slider. Left-click opens the slider without toggling the hold.
- The left end turns the hold off; choose 15 minutes to 8 hours in 15-minute
  steps, or the far right (ON) for an unlimited hold. Selecting a duration starts a
  fresh timer, and the hold stops when that timer expires. The panel displays
  the remaining time in hours, minutes, and seconds.
- Move the pointer away from the icon and panel, or click outside, to close it.
  Only failures send an Omarchy notification.
- The `clouddown.fast-lid` shell toggle can also be used from Omarchy's shell
  interface.

![Fast Lid panel: a timed hold and the off state](panel.png)

## Safety

A laptop running closed can overheat and consume battery quickly. Keep vents
unobstructed, do not place a running laptop in a bag, and monitor its battery
and temperature.

## Install and remove

```sh
omarchy plugin add https://github.com/CloudDown/fast-lid.git --enable
omarchy plugin remove clouddown.fast-lid
```

Fast Lid uses systemd (`systemd-inhibit`, `busctl`), `gdbus`, `pactl`, `jq`,
Bash and Omarchy's notification helper. It listens for lid events only while
a hold is active, with no lid polling or extra daemon. It does not download
software, access the network, or write plugin state to disk. Removing the
plugin stops its processes and does not leave plugin-owned files or settings
behind.

## License

MIT. See [`../LICENSE`](../LICENSE).
