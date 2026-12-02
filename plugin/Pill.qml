import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The pill: a thin tab at the top of the screen that opens into two buttons while the
// pointer is on it, and folds back 300 ms after the pointer leaves.
BorderSurface {
  id: pill
  property bool locked: false
  property bool expanded: hover.hovered || collapse.running

  width: expanded ? row.implicitWidth + 2 * Style.space(6) : Style.space(64)
  height: expanded ? row.implicitHeight + 2 * Style.space(4) : Style.space(6)
  color: Util.alpha(Commons.Color.background, 0.97)
  borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))
  radius: Style.cornerRadius

  HoverHandler {
    id: hover
    onHoveredChanged: if (!hovered) collapse.restart()
  }
  Timer { id: collapse; interval: 300 }

  // Width probes for the lock button's two labels (hidden, never painted).
  Button { id: lockProbeLocked; visible: false; text: "🔒 Keys → Mac" }
  Button { id: lockProbeUnlocked; visible: false; text: "🔓 Keys → Omarchy" }

  Row {
    id: row
    anchors.centerIn: parent
    visible: pill.expanded

    Button {
      // Fixed at the wider label's size, so the buttons don't shift under the pointer
      // when a click flips the label.
      width: Math.max(lockProbeLocked.implicitWidth, lockProbeUnlocked.implicitWidth)
      active: pill.locked
      text: pill.locked ? "🔒 Keys → Mac" : "🔓 Keys → Omarchy"
      onClicked: Quickshell.execDetached(["hyprctl", "eval", "mac_remote.toggle_lock()"])
    }
    Button {
      text: "⤢ Exit fullscreen"
      onClicked: Quickshell.execDetached(["hyprctl", "eval", "mac_remote.toggle_fullscreen()"])
    }
  }
}
