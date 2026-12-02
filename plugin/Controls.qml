import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland

// Summoned by mac-remote.lua over a fullscreen Mac window, hidden by it too (hiding
// unloads this item, so there is no close()). `locked` starts from the payload and then
// follows the pass-through submap, so the module never has to push lock changes here.
Item {
  id: root
  property string monitor: ""
  property bool locked: false

  // payload: {"monitor":"DP-1","locked":true}
  function open(payloadJson) {
    var p = {}
    try { p = JSON.parse(payloadJson || "{}") } catch (e) { p = {} }
    root.monitor = String(p.monitor || "")
    root.locked = p.locked === true
  }

  // Quickshell's `screen` reads back a real QScreen even after null is assigned, so
  // visibility follows this lookup instead of reading `screen` back.
  readonly property var targetScreen: Quickshell.screens.find(s => s.name === root.monitor) ?? null

  // Hyprland announces every submap change: data is the new name, "" after a reset.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event.name === "submap") root.locked = event.data === "mac-remote-passthrough"
    }
  }

  // The window is exactly the pill's size, so there is nothing else to mask off: only the
  // pill takes pointer input and the rest of the Mac screen is untouched.
  PanelWindow {
    screen: root.targetScreen
    visible: root.targetScreen !== null
    anchors.top: true
    implicitWidth: Math.ceil(pill.width)
    implicitHeight: Math.ceil(pill.height)
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    WlrLayershell.namespace: "mac-remote-controls"

    Pill { id: pill; locked: root.locked }
  }
}
