import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A button for the bar (or the tray drawer) that opens the ports popup.
// Ports.qml is the popup; this only summons it.
BarWidget {
  id: root
  moduleName: "saksham.ports"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function toggle() {
    if (!root.bar) return
    // Same route the menu button takes: the shell directly, the CLI if that is unavailable.
    if (!root.bar.shell || typeof root.bar.shell.toggle !== "function" || !root.bar.shell.toggle("saksham.ports", "{}"))
      root.bar.run("omarchy-shell shell toggle saksham.ports")
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F0317}"
    tooltipText: strings.t("tooltip")
    onPressed: function(mouseButton) { root.toggle() }
  }
}
