import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons

// One shared inhibitor for every bar surface. A bar is instantiated once per
// monitor; keeping the process and its state here means clicking the icon on
// any screen toggles the same machine-wide hold, and disabling or removing the
// plugin tears the service down and releases the lock automatically.
Item {
  id: root

  readonly property bool held: wantHeld && workerReady && monitorReady
  property bool wantHeld: false
  property bool workerReady: false
  property bool monitorReady: false
  property bool stopping: false
  property bool syncing: false
  property bool syncPending: false
  property string lastError: ""
  // 0 is off; 33 is unlimited; other values are 15-minute increments.
  property int durationStep: 0
  property double expiresAt: 0
  property int remainingSeconds: 0

  function updateCountdown() {
    remainingSeconds = expiresAt > 0 ? Math.max(0, Math.ceil((expiresAt - Date.now()) / 1000)) : 0
    if (expiresAt > 0 && remainingSeconds === 0) setHeld(false)
  }

  function setDuration(step) {
    step = Math.max(0, Math.min(33, Math.round(Number(step) || 0)))
    durationStep = step
    expiresAt = step > 0 && step < 33 ? Date.now() + step * 15 * 60 * 1000 : 0
    updateCountdown()
    setHeld(step > 0)
  }

  function setHeld(next) {
    next = !!next
    if (next === wantHeld) return

    wantHeld = next

    if (next) {
      lastError = ""
      if (durationStep === 0) durationStep = 33
      startIfIdle()
    } else {
      durationStep = 0
      expiresAt = 0
      remainingSeconds = 0
      startup.stop()
      // EOF asks the worker to restore first, then exit and release logind.
      stopping = true
      inhibitor.stdinEnabled = false
      if (lidMonitor.running) lidMonitor.running = false
    }
  }

  function toggle() {
    setHeld(!wantHeld)
  }

  function startIfIdle() {
    if (!wantHeld || inhibitor.running || lidMonitor.running) return
    stopping = false
    workerReady = false
    monitorReady = false
    syncing = false
    syncPending = false
    lidMonitor.line = ""
    lidMonitor.discardLine = false
    inhibitor.stdinEnabled = true
    inhibitor.running = true
    startup.restart()
  }

  function syncLid() {
    if (!held) return
    if (syncing) {
      syncPending = true
      return
    }
    syncing = true
    syncPending = false
    inhibitor.write("sync\n")
  }

  function notifyFailure(title, message) {
    Quickshell.execDetached([
      "/usr/share/omarchy/bin/omarchy-notification-send",
      "--app-name", "Fast Lid", "-u", "critical", "-t", "6000", title, message
    ])
  }

  function failHold(message) {
    setHeld(false)
    lastError = message
    notifyFailure("Lid hold failed", message)
  }

  Timer {
    id: startup
    interval: 5000
    onTriggered: {
      root.failHold("Could not start the lid hold or connect to logind.")
      if (inhibitor.running && !root.workerReady) inhibitor.running = false
    }
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.expiresAt > 0
    onTriggered: root.updateCountdown()
  }

  // logind treats a block inhibitor on handle-lid-switch as a reason to ignore
  // the lid entirely. idle is inhibited too, so an unattended machine does not
  // suspend on its idle timeout while agents are still working. sleep is
  // deliberately not inhibited: an explicit suspend or shutdown still works,
  // and a critical battery can still take the machine down safely.
  Process {
    id: inhibitor
    running: false
    // Pass the path as argv, not as shell source or a shell command string.
    command: [
      "/usr/bin/systemd-inhibit", "--no-ask-password", "--what=handle-lid-switch:idle",
      "--who=Omarchy Fast Lid", "--why=Keep agents working while the laptop lid is closed",
      "--mode=block", "/usr/bin/bash", "-p", "--",
      decodeURIComponent(Qt.resolvedUrl("lid-session.sh").toString().slice(7))
    ]
    stdout: SplitParser {
      onRead: function(line) {
        if (line === "ready" && root.wantHeld && !root.stopping) {
          root.workerReady = true
          lidMonitor.running = true
        } else if (line === "synced") {
          root.syncing = false
          if (root.syncPending) root.syncLid()
        } else if (line === "apply-failed") {
          root.notifyFailure("Lid action failed", "Could not read the lid state or switch off all keyboard lights and audio outputs.")
        } else if (line === "restore-failed") {
          root.notifyFailure("Lid restore failed", "Check your keyboard brightness and audio mute settings.")
        }
      }
    }
    onExited: {
      root.workerReady = false
      if (!root.stopping) root.failHold("systemd-inhibit exited unexpectedly.")
      if (lidMonitor.running) lidMonitor.running = false
      root.startIfIdle()
    }
  }

  Process {
    id: lidMonitor
    property string line: ""
    property bool discardLine: false
    command: ["/usr/bin/gdbus", "monitor", "--system",
      "--dest", "org.freedesktop.login1", "--object-path", "/org/freedesktop/login1"]
    environment: ({ LC_ALL: "C" })
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(chunk) {
        // Keep at most one bounded line even if an unrelated signal is large.
        for (const part of chunk.match(/[^\n]+|\n/g) || []) {
          if (part === "\n") {
            if (!lidMonitor.discardLine) lidMonitor.handleLine(lidMonitor.line)
            lidMonitor.line = ""
            lidMonitor.discardLine = false
          } else if (!lidMonitor.discardLine) {
            if (lidMonitor.line.length + part.length <= 1024) {
              lidMonitor.line += part
            } else {
              lidMonitor.discardLine = true
            }
          }
        }
      }
    }
    function handleLine(line: string) {
      if (!root.wantHeld || root.stopping) return
      if (line.startsWith("The name org.freedesktop.login1 is owned by ")) {
        root.monitorReady = true
        startup.stop()
        root.syncLid() // Also handle activation with the lid already closed.
      } else if (line === "The name org.freedesktop.login1 does not have an owner") {
        if (root.monitorReady) root.failHold("Lost the connection to logind.")
      } else if (line.startsWith("/org/freedesktop/login1: org.freedesktop.DBus.Properties.PropertiesChanged ")
                 && line.includes("'LidClosed'")) {
        root.syncLid()
      }
    }
    onExited: {
      root.monitorReady = false
      if (!root.stopping) root.failHold("The logind lid monitor exited unexpectedly.")
      root.startIfIdle()
    }
  }

  Component.onDestruction: {
    root.wantHeld = false
    inhibitor.stdinEnabled = false
  }

  ShellIpc {
    target: "clouddown.fast-lid"

    function status(): string {
      return root.held ? "enabled" : root.wantHeld ? "starting" : "disabled"
    }

    function enable(): string {
      root.setHeld(true)
      return status()
    }

    function disable(): string {
      root.setHeld(false)
      return "disabled"
    }

    function toggle(): string {
      root.toggle()
      return status()
    }
  }
}
