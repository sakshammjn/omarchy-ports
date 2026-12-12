import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Ports: what is listening on this machine, and a way to stop it.
//
// An overlay in the same family as the emoji picker and clipboard manager:
// summoned by a key, keyboard first, themed from the [menu] surface tokens.
// ports.py does the scanning and the signalling; this file is only the view.
Item {
  id: root

  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null

  // ---- State
  property bool opened: false
  property string filterText: ""
  property var allRows: []           // every listener, arranged (dev servers first)
  property var view: []              // allRows after the filter
  property var elapsedByKey: ({})    // key -> seconds running, as of the last scan
  property string lastSignature: ""
  property bool loaded: false
  property string scanError: ""
  property int selectedIndex: 0
  property string selectedKey: ""

  // A pending kill. Pinned to the process that was on screen when the key was
  // pressed (pid plus start time), so a refresh cannot change what Enter hits.
  property var confirmRow: null
  property string confirmSignal: "TERM"
  readonly property bool confirming: confirmRow !== null

  property string statusText: ""
  property string statusTone: "ok"   // ok | warn | error

  // ---- Theme. Shares the [menu] surface tokens, so a theme that styles the
  //      menu styles this too.
  readonly property color background: Commons.Color.menu.background
  readonly property color foreground: Commons.Color.menu.text
  readonly property color border: Commons.Color.menu.border
  readonly property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  readonly property color scrim: Commons.Color.menu.scrim
  readonly property color selectedBackground: Commons.Color.menu.selectedBackground
  readonly property color selectedText: Commons.Color.menu.selectedText
  readonly property color dim: Util.alpha(foreground, 0.6)
  readonly property color faint: Util.alpha(foreground, 0.12)
  readonly property color warn: Commons.Color.warning
  readonly property color danger: Commons.Color.urgent
  readonly property int cornerRadius: Style.cornerRadius
  readonly property string fontFamily: Style.font.menuFamily
  readonly property int contentMargin: Style.spacing.panelPadding

  readonly property int cardWidth: Math.min(Style.space(940), panel.width - Style.gapsOut * 2)
  readonly property int cardHeight: Math.min(Style.space(620), panel.height - Style.gapsOut * 2)
  readonly property int rowHeight: Style.space(54)

  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("ports.py")).replace(/^file:\/\//, ""))

  // ---- Open / close
  function open(payloadJson) {
    root.opened = true
    root.filterText = ""
    root.selectedIndex = 0
    root.selectedKey = ""
    root.confirmRow = null
    root.statusText = ""
    root.rebuildView(false)
    root.scan()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    root.opened = false
    root.confirmRow = null
  }

  function dismiss() {
    root.close()
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "saksham.ports")
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  // ---- Scanning
  function scan() {
    if (scanProcess.running) return
    scanProcess.running = true
  }

  function applyScan(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) { data = null }
    if (!data || !Array.isArray(data.rows)) {
      root.scanError = data && data.error ? String(data.error) : "unreadable output"
      return
    }
    root.scanError = ""
    root.loaded = true

    var arranged = Model.arrange(data.rows)
    var elapsed = ({})
    for (var i = 0; i < arranged.length; i++) elapsed[arranged[i].key] = arranged[i].elapsed
    root.elapsedByKey = elapsed

    // Replacing the model rebuilds every delegate. Only do it when something
    // other than the running time changed.
    var signature = Model.signature(arranged)
    if (signature !== root.lastSignature) {
      root.lastSignature = signature
      root.allRows = arranged
      root.rebuildView(true)
    }
    root.checkConfirmTarget()
  }

  // Rebuild what the list shows. The cursor stays on the same process across
  // refreshes; if that process is gone it stays at the same place in the list.
  function rebuildView(keepSelection) {
    var key = keepSelection ? root.selectedKey : ""
    var previous = keepSelection ? root.selectedIndex : 0
    var scrollY = list.contentY

    root.view = Model.filter(root.allRows, root.filterText)
    root.selectedIndex = Model.reselect(root.view, key, previous)
    root.selectedKey = root.view.length > 0 ? root.view[root.selectedIndex].key : ""

    Qt.callLater(function() {
      if (keepSelection) list.contentY = scrollY
      if (root.view.length > 0) list.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    })
  }

  function setFilter(text) {
    root.filterText = text
    root.rebuildView(false)
  }

  function currentRow() {
    return root.selectedIndex >= 0 && root.selectedIndex < root.view.length ? root.view[root.selectedIndex] : null
  }

  function setSelected(index) {
    if (index < 0 || index >= root.view.length) return
    root.selectedIndex = index
    root.selectedKey = root.view[index].key
    list.positionViewAtIndex(index, ListView.Contain)
  }

  function select(delta) {
    var count = root.view.length
    if (count === 0) return
    pointerGate.reset()
    root.setSelected((root.selectedIndex + delta + count) % count)
  }

  function selectBy(delta) {
    var count = root.view.length
    if (count === 0) return
    pointerGate.reset()
    root.setSelected(Math.max(0, Math.min(count - 1, root.selectedIndex + delta)))
  }

  // ---- Status line
  function say(text, tone) {
    root.statusText = text
    root.statusTone = tone || "ok"
    statusTimer.restart()
  }

  // ---- Killing
  function ownerWarning(row) {
    if (row.uid === 0) return strings.t("warn.root")
    if (row.system) return strings.t("warn.system").arg(row.user)
    if (!row.mine) return strings.t("warn.other").arg(row.user)
    return ""
  }

  function requestKill(signal) {
    var row = root.currentRow()
    if (!row) return
    if (row.pid <= 0) {
      root.say(strings.t("status.noPid").arg(row.port), "warn")
      return
    }
    root.confirmSignal = signal
    root.confirmRow = row
  }

  function cancelConfirm() {
    root.confirmRow = null
  }

  // The target can exit on its own while the question is up.
  function checkConfirmTarget() {
    if (!root.confirmRow) return
    for (var i = 0; i < root.allRows.length; i++)
      if (root.allRows[i].key === root.confirmRow.key && root.allRows[i].start === root.confirmRow.start) return
    root.confirmRow = null
    root.say(strings.t("status.gone"), "warn")
  }

  function confirmKill() {
    var row = root.confirmRow
    if (!row || killProcess.running) return
    root.confirmRow = null
    killProcess.target = row
    killProcess.signal = root.confirmSignal
    killProcess.command = ["python3", root.helperPath, "kill", String(row.pid), String(row.start), root.confirmSignal]
    killProcess.running = true
  }

  function killFinished(text) {
    var row = killProcess.target
    var result = null
    try { result = JSON.parse(text) } catch (e) { result = null }
    if (!row) return

    if (result && result.ok) {
      root.say(strings.t(killProcess.signal === "KILL" ? "status.sentKill" : "status.sentTerm").arg(row.name).arg(row.pid), "ok")
    } else {
      var reason = result && result.error ? String(result.error) : "unknown"
      if (reason === "gone") root.say(strings.t("status.gone"), "warn")
      else if (reason === "replaced") root.say(strings.t("status.replaced"), "warn")
      else if (reason === "permission") root.say(strings.t("status.permission").arg(row.name).arg(row.pid), "error")
      else if (reason === "refused") root.say(strings.t("status.refused"), "error")
      else root.say(strings.t("status.failed").arg(row.pid).arg(reason), "error")
    }
    // Give the process a moment to go before looking again.
    rescanSoon.restart()
  }

  // ---- Other actions
  function openInBrowser() {
    var row = root.currentRow()
    if (!row) return
    Quickshell.execDetached(["xdg-open", "http://localhost:" + row.port])
    root.dismiss()
  }

  function copyPort() {
    var row = root.currentRow()
    if (!row) return
    Quickshell.execDetached(["wl-copy", String(row.port)])
    root.say(strings.t("status.copied").arg(row.port), "ok")
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  PointerMoveGate {
    id: pointerGate
    referenceItem: card
  }

  // Only runs while the popup is on screen.
  Timer {
    interval: 2000
    repeat: true
    running: root.opened
    onTriggered: root.scan()
  }

  Timer {
    id: rescanSoon
    interval: 350
    onTriggered: if (root.opened) root.scan()
  }

  Timer {
    id: statusTimer
    interval: 4000
    onTriggered: root.statusText = ""
  }

  Process {
    id: scanProcess
    command: ["python3", root.helperPath, "scan"]
    stdout: StdioCollector { id: scanOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (!root.opened) return
      if (exitCode === 0) root.applyScan(scanOut.text)
      else root.scanError = "exit " + exitCode
    }
  }

  Process {
    id: killProcess
    property var target: null
    property string signal: "TERM"
    stdout: StdioCollector { id: killOut; waitForEnd: true }
    onExited: function(exitCode) { root.killFinished(exitCode === 0 ? killOut.text : "") }
  }

  // ---- Small pieces
  component Tag: Rectangle {
    id: tag
    property string label: ""
    property color tone: root.foreground
    property bool filled: false
    implicitWidth: tagText.implicitWidth + Style.space(12)
    implicitHeight: tagText.implicitHeight + Style.space(4)
    radius: Math.min(root.cornerRadius, height / 2)
    color: filled ? tone : Util.alpha(tone, 0.14)
    border.width: filled ? 0 : 1
    border.color: Util.alpha(tone, 0.45)

    Text {
      id: tagText
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: tag.label
      color: tag.filled ? root.background : tag.tone
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }
  }

  component Cap: Row {
    id: cap
    property string keys: ""
    property string label: ""
    spacing: Style.space(5)

    Rectangle {
      anchors.verticalCenter: parent.verticalCenter
      width: capText.implicitWidth + Style.space(10)
      height: capText.implicitHeight + Style.space(4)
      radius: Math.min(root.cornerRadius, Style.space(5))
      color: root.faint
      Text {
        id: capText
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: cap.keys
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }
    }
    Text {
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: cap.label
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    WlrLayershell.namespace: "omarchy-ports"

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          var mods = event.modifiers
          var ctrl = (mods & Qt.ControlModifier) !== 0
          var alt = (mods & (Qt.AltModifier | Qt.MetaModifier)) !== 0
          var shift = (mods & Qt.ShiftModifier) !== 0
          var enter = event.key === Qt.Key_Return || event.key === Qt.Key_Enter

          // A question is up: it takes every key until it is answered.
          if (root.confirming) {
            if (enter || (event.key === Qt.Key_Y && !ctrl && !alt)) root.confirmKill()
            else if (event.key === Qt.Key_Escape || (event.key === Qt.Key_N && !ctrl && !alt)) root.cancelConfirm()
            event.accepted = true
            return
          }

          if (event.key === Qt.Key_Escape) {
            if (root.filterText) root.setFilter("")
            else root.dismiss()
          } else if (Util.editsFilter(event, root.filterText)) {
            root.setFilter(Util.editedFilter(event, root.filterText))
          } else if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
            root.select(1)
          } else if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
            root.select(-1)
          } else if (event.key === Qt.Key_PageDown) {
            root.selectBy(Math.max(1, Math.floor(list.height / root.rowHeight) - 1))
          } else if (event.key === Qt.Key_PageUp) {
            root.selectBy(-Math.max(1, Math.floor(list.height / root.rowHeight) - 1))
          } else if (event.key === Qt.Key_Home) {
            root.selectBy(-root.view.length)
          } else if (event.key === Qt.Key_End) {
            root.selectBy(root.view.length)
          } else if (enter && !ctrl && !alt) {
            root.requestKill(shift ? "KILL" : "TERM")
          } else if (event.key === Qt.Key_K && shift && !ctrl && !alt) {
            root.requestKill("KILL")
          } else if (event.key === Qt.Key_O && ctrl) {
            root.openInBrowser()
          } else if (event.key === Qt.Key_C && ctrl) {
            root.copyPort()
          } else if (!ctrl && !alt && event.text && event.text.length === 1
                     && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127) {
            root.setFilter(root.filterText + event.text)
          } else {
            return
          }
          event.accepted = true
        }
      }

      ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: Style.spacing.md

        // ---- Search
        RowLayout {
          Layout.fillWidth: true
          Layout.preferredHeight: Math.max(Style.space(34), Style.font.title + Style.spacing.controlPaddingY * 2)
          spacing: Style.spacing.lg

          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            text: root.filterText || strings.t("search")
            color: root.foreground
            opacity: root.filterText ? 1 : 0.58
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            elide: Text.ElideRight
          }

          Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignVCenter
            visible: root.loaded
            text: strings.tn("count", root.view.length).arg(Commons.I18n.formatNumber(root.view.length))
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }

        Rectangle { Layout.fillWidth: true; height: 1; color: root.faint }

        // ---- List
        Item {
          Layout.fillWidth: true
          Layout.fillHeight: true

          ListView {
            id: list
            anchors.fill: parent
            model: root.view
            clip: true
            spacing: Style.space(2)
            boundsBehavior: Flickable.StopAtBounds
            cacheBuffer: root.rowHeight * 8

            section.property: "group"
            section.criteria: ViewSection.FullString
            section.delegate: Item {
              required property string section
              width: list.width
              height: Style.space(28)

              Text {
                textFormat: Text.PlainText
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.rowPaddingX
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Style.space(4)
                text: strings.t("section." + parent.section).toUpperCase()
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1
              }
            }

            WheelHandler {
              acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
              target: null
              onWheel: function(event) {
                var delta = event.pixelDelta.y * Style.touchpadScrollFactor || event.angleDelta.y / 120 * root.rowHeight * 2
                if (delta === 0) return
                pointerGate.reset()
                var bottom = list.originY + Math.max(0, list.contentHeight - list.height)
                list.contentY = Math.max(list.originY, Math.min(bottom, list.contentY - delta))
                event.accepted = true
              }
            }

            delegate: Rectangle {
              id: del
              required property int index
              required property var modelData

              readonly property bool current: index === root.selectedIndex
              readonly property bool hidden: modelData.pid === 0
              readonly property color fg: current ? root.selectedText : root.foreground

              width: list.width
              height: root.rowHeight
              radius: root.cornerRadius
              color: current ? root.selectedBackground : "transparent"

              // Fixed-width columns pinned with anchors, so the port, address and
              // uptime line up on every row however long the command line is.
              Item {
                anchors.fill: parent
                anchors.leftMargin: Style.spacing.rowPaddingX
                anchors.rightMargin: Style.spacing.rowPaddingX

                // Port
                Text {
                  id: portCol
                  textFormat: Text.PlainText
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(78)
                  text: ":" + del.modelData.port
                  color: del.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                  elide: Text.ElideRight
                }

                // Process: name, kind, pid, then the full command line
                ColumnLayout {
                  anchors.left: portCol.right
                  anchors.leftMargin: Style.spacing.xxl
                  anchors.right: bindCol.left
                  anchors.rightMargin: Style.spacing.xxl
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.lg

                    Text {
                      textFormat: Text.PlainText
                      Layout.maximumWidth: Style.space(220)
                      text: del.hidden ? strings.t("owner.hidden") : del.modelData.name
                      color: del.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                      font.italic: del.hidden
                      elide: Text.ElideRight
                    }
                    Tag {
                      visible: del.modelData.kind !== ""
                      label: del.modelData.kind
                      tone: Commons.Color.accent
                    }
                    Text {
                      textFormat: Text.PlainText
                      visible: !del.hidden
                      text: strings.t("pid").arg(del.modelData.pid)
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }
                    Tag {
                      visible: del.modelData.needsRoot
                      label: strings.t("tag.needsRoot")
                      tone: root.warn
                    }
                    Item { Layout.fillWidth: true }
                  }

                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: del.hidden ? strings.t("owner.hiddenHint") : del.modelData.cmdline
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideMiddle
                  }
                }

                // Where it is reachable from
                ColumnLayout {
                  id: bindCol
                  anchors.right: ageCol.left
                  anchors.rightMargin: Style.spacing.xxl
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(150)
                  spacing: Style.space(2)

                  Tag {
                    label: del.modelData.exposed ? strings.t("tag.exposed") : strings.t("tag.local")
                    tone: del.modelData.exposed ? root.warn : root.dim
                    filled: del.modelData.exposed
                  }
                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: Model.bindLabel(del.modelData)
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }

                // Running for
                Text {
                  id: ageCol
                  textFormat: Text.PlainText
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(64)
                  horizontalAlignment: Text.AlignRight
                  text: Model.formatElapsed(root.elapsedByKey[del.modelData.key], {
                    s: strings.t("age.s"), m: strings.t("age.m"), h: strings.t("age.h"), d: strings.t("age.d")
                  })
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: function(mouse) {
                  if (!pointerGate.moved(rowMouse, mouse)) return
                  root.setSelected(del.index)
                }
                onClicked: root.setSelected(del.index)
              }
            }
          }

          // Empty states: nothing listening, nothing matching, or not scanned yet.
          Column {
            anchors.centerIn: parent
            width: parent.width - 2 * root.contentMargin
            spacing: Style.space(8)
            visible: root.view.length === 0

            Text {
              textFormat: Text.PlainText
              text: root.scanError !== "" ? "󰀦" : (root.loaded ? "󰈉" : "󰑓")
              color: root.selectedText
              opacity: 0.8
              font.family: root.fontFamily
              font.pixelSize: Style.font.displayLarge
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
            }
            Text {
              textFormat: Text.PlainText
              text: root.scanError !== "" ? strings.t("scanFailed").arg(root.scanError)
                : !root.loaded ? strings.t("loading")
                : root.filterText !== "" ? strings.t("noMatches").arg(root.filterText)
                : strings.t("empty.title")
              color: root.foreground
              opacity: 0.8
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
              wrapMode: Text.Wrap
            }
            Text {
              textFormat: Text.PlainText
              visible: root.loaded && root.filterText === "" && root.scanError === ""
              text: strings.t("empty.detail")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
              wrapMode: Text.Wrap
            }
          }
        }

        Rectangle { Layout.fillWidth: true; height: 1; color: root.faint }

        // ---- Footer: the question when there is one, else the status line and the keys
        Item {
          id: footer
          Layout.fillWidth: true
          Layout.preferredHeight: root.confirming ? confirmBox.implicitHeight : hints.implicitHeight

          Column {
            id: hints
            width: parent.width
            spacing: Style.space(6)
            visible: !root.confirming

            Text {
              textFormat: Text.PlainText
              visible: root.statusText !== ""
              width: parent.width
              text: root.statusText
              color: root.statusTone === "error" ? root.danger : root.statusTone === "warn" ? root.warn : root.selectedText
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }

            Flow {
              width: parent.width
              spacing: Style.space(14)
              Cap { keys: "↑↓"; label: strings.t("hint.navigate") }
              Cap { keys: "Enter"; label: strings.t("hint.stop") }
              Cap { keys: "⇧K"; label: strings.t("hint.force") }
              Cap { keys: "^O"; label: strings.t("hint.open") }
              Cap { keys: "^C"; label: strings.t("hint.copy") }
              Cap { keys: "Esc"; label: strings.t("hint.close") }
            }
          }

          Column {
            id: confirmBox
            width: parent.width
            spacing: Style.space(4)
            visible: root.confirming
            opacity: root.confirming ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

            readonly property string warning: root.confirmRow ? root.ownerWarning(root.confirmRow) : ""

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.confirmRow
                ? strings.t(root.confirmSignal === "KILL" ? "confirm.kill" : "confirm.term")
                    .arg(root.confirmRow.name).arg(root.confirmRow.pid).arg(root.confirmRow.port)
                : ""
              color: root.confirmSignal === "KILL" ? root.danger : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: strings.t(root.confirmSignal === "KILL" ? "confirm.killDetail" : "confirm.termDetail")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              visible: confirmBox.warning !== ""
              text: "⚠ " + confirmBox.warning
              color: root.danger
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              wrapMode: Text.Wrap
            }
            Row {
              spacing: Style.space(14)
              topPadding: Style.space(2)
              Cap { keys: "Enter / y"; label: strings.t("confirm.yes") }
              Cap { keys: "Esc / n"; label: strings.t("confirm.no") }
            }
          }
        }
      }
    }
  }
}
