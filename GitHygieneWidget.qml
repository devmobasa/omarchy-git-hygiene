import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "model/GitHygieneModel.js" as GitHygieneModel

// Git repo hygiene badge: counts dirty and unpushed repos across configured
// roots. Scans on load, on click, and on a configurable interval; each scan
// is one `find` plus sequential git status/remote/for-each-ref per repo, all
// fixed argument arrays. The badge takes the bar's active color when
// something needs attention and dims when everything is clean.
BarWidget {
  id: root
  moduleName: "community.git-hygiene"

  readonly property var roots: GitHygieneModel.normalizeRoots(
    setting("roots", GitHygieneModel.DEFAULT_ROOTS), Quickshell.env("HOME"))
  readonly property real intervalMs: GitHygieneModel.scanIntervalMs(
    setting("scanIntervalMinutes", GitHygieneModel.DEFAULT_SCAN_MINUTES))

  property bool scanning: false
  property var pendingRepos: []
  property var scannedRepos: []
  property var summary: GitHygieneModel.summarize([])
  property string scanError: ""
  property string openError: ""
  property bool opened: false
  property bool popoutSwitchClosing: false
  property int selectedIndex: -1

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function open() {
    opened = true
    selectedIndex = scannedRepos.length > 0 ? 0 : -1
    requestScan()
    Qt.callLater(ensureSelectionVisible)
  }

  function close() { opened = false }

  function toggle() {
    if (opened) close()
    else open()
  }

  function ensureSelectionVisible() {
    if (selectedIndex >= 0 && selectedIndex < scannedRepos.length)
      repoList.positionViewAtIndex(selectedIndex, ListView.Contain)
  }

  function moveSelection(delta) {
    if (scannedRepos.length === 0) return
    selectedIndex = Math.max(0, Math.min(scannedRepos.length - 1,
      (selectedIndex < 0 ? 0 : selectedIndex) + delta))
    ensureSelectionVisible()
  }

  function pageSelection(direction) {
    var rowsPerPage = Math.max(1, Math.floor(repoList.height / Style.space(64)))
    moveSelection(direction * rowsPerPage)
  }

  function openSelected() {
    if (selectedIndex >= 0 && selectedIndex < scannedRepos.length)
      openRepo(scannedRepos[selectedIndex].path)
  }

  function openRepo(path) {
    if (fileManagerProcess.running) return
    var allowed = false
    for (var i = 0; i < scannedRepos.length; i++) {
      if (scannedRepos[i].path === path) { allowed = true; break }
    }
    if (!allowed) return
    openError = ""
    fileManagerProcess.command = ["xdg-open", path]
    runProcess(fileManagerProcess)
    close()
  }

  function requestScan() {
    if (scanning || roots.length === 0) return
    scanning = true
    scanError = ""
    findProcess.command = GitHygieneModel.findCommand(roots)
    runProcess(findProcess)
  }

  function finishScan(message) {
    scanning = false
    scanError = message || ""
    summary = GitHygieneModel.summarize(scannedRepos)
  }

  function scanNextRepo() {
    if (pendingRepos.length === 0) {
      finishScan("")
      return
    }
    var next = pendingRepos[0]
    pendingRepos = pendingRepos.slice(1)
    gitProcess.repoPath = next
    gitProcess.draftStatus = null
    gitProcess.draftRemotes = []
    startGit("status", GitHygieneModel.statusCommand(next))
  }

  function startGit(phase, command) {
    gitProcess.phase = phase
    gitProcess.command = command
    Qt.callLater(function () { root.runProcess(gitProcess) })
  }

  function handleGitExit(exitCode, text) {
    var phase = gitProcess.phase
    if (phase === "status") {
      if (exitCode !== 0) {
        root.scannedRepos = root.scannedRepos.concat([GitHygieneModel.emptyRepo(gitProcess.repoPath)])
        root.scanNextRepo()
        return
      }
      gitProcess.draftStatus = GitHygieneModel.parseStatus(text)
      startGit("remote", GitHygieneModel.remoteCommand(gitProcess.repoPath))
      return
    }
    if (phase === "remote") {
      gitProcess.draftRemotes = exitCode === 0 ? GitHygieneModel.parseRemotes(text) : []
      startGit("refs", GitHygieneModel.forEachRefCommand(gitProcess.repoPath))
      return
    }
    var status = gitProcess.draftStatus
    var refs = exitCode === 0
      ? GitHygieneModel.parseRefs(text, status ? status.branch : "")
      : { localBranches: [], remoteOnly: [] }
    root.scannedRepos = root.scannedRepos.concat([
      GitHygieneModel.assembleRepo(gitProcess.repoPath, status, gitProcess.draftRemotes, refs)
    ])
    root.scanNextRepo()
  }

  // Quickshell emits no `exited` when a binary cannot be started, only
  // runningChanged — an exit that was never seen is a start failure.
  function runProcess(proc) {
    proc.exitSeen = false
    proc.running = true
  }

  Process {
    id: findProcess
    property bool exitSeen: false
    command: ["find", "/nonexistent", "-maxdepth", "1", "-name", ".git"]
    onRunningChanged: if (!running && !exitSeen) root.finishScan("find could not be started")

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        findProcess.exitSeen = true
        root.pendingRepos = GitHygieneModel.parseFindOutput(text)
        root.scannedRepos = []
        root.scanNextRepo()
      }
    }
  }

  Process {
    id: gitProcess
    property bool exitSeen: false
    property string repoPath: ""
    property string phase: "status"
    property var draftStatus: null
    property var draftRemotes: []
    command: ["git", "--version"]
    onRunningChanged: if (!running && !exitSeen) root.finishScan("git could not be started")

    stdout: StdioCollector {
      id: gitStdout
      waitForEnd: true
    }

    onExited: function (exitCode) {
      exitSeen = true
      root.handleGitExit(exitCode, String(gitStdout.text || ""))
    }
  }

  Process {
    id: fileManagerProcess
    property bool exitSeen: false
    command: ["xdg-open", Quickshell.env("HOME")]
    onRunningChanged: if (!running && !exitSeen) root.openError = "File manager could not be started"
    onExited: function (exitCode) {
      exitSeen = true
      if (exitCode !== 0) root.openError = "File manager could not open that folder"
    }
  }

  // Interval rescan (weather-style ambient cadence); 0 disables it. The
  // initial scan fires once shortly after load.
  Timer {
    running: root.intervalMs > 0
    interval: Math.max(60000, root.intervalMs)
    repeat: true
    onTriggered: root.requestScan()
  }

  Timer {
    running: true
    interval: 3000
    repeat: false
    onTriggered: root.requestScan()
  }

  IpcHandler {
    target: "community.git-hygiene"

    function scan(): string {
      root.requestScan()
      return "scanning"
    }

    function status(): string {
      return JSON.stringify(root.summary)
    }
  }

  WidgetButton {
    id: button
    bar: root.bar
    text: "󰊢"
    active: root.summary.attention
    dimmed: !root.summary.attention && !root.scanning
    tooltipText: root.openError !== ""
      ? "Git hygiene: " + root.openError
      : (root.scanError !== ""
      ? "Git hygiene: " + root.scanError
      : (root.scanning ? "Scanning repos…"
        : GitHygieneModel.summaryLine(root.summary) + " — click to browse"))
    onPressed: function (mouseButton) {
      if (mouseButton === Qt.RightButton) root.requestScan()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: dropdown
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: dropdown.fittedContentWidth(Style.space(460))
    contentHeight: dropdown.fittedContentHeight(Style.space(590), Style.space(640))

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true

      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function (event) {
        if (event.key === Qt.Key_Escape) root.close()
        else if (event.key === Qt.Key_Down || event.text === "j") root.moveSelection(1)
        else if (event.key === Qt.Key_Up || event.text === "k") root.moveSelection(-1)
        else if (event.key === Qt.Key_PageDown) root.pageSelection(1)
        else if (event.key === Qt.Key_PageUp) root.pageSelection(-1)
        else if (event.key === Qt.Key_Home) {
          root.selectedIndex = root.scannedRepos.length > 0 ? 0 : -1
          root.ensureSelectionVisible()
        } else if (event.key === Qt.Key_End) {
          root.selectedIndex = root.scannedRepos.length - 1
          root.ensureSelectionVisible()
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
          root.openSelected()
        } else if (event.text === "r" || event.text === "R") {
          root.requestScan()
        } else {
          return
        }
        event.accepted = true
      }

      Column {
        id: panelHeader
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Style.space(5)

        Row {
          width: parent.width
          spacing: Style.space(8)

          Column {
            width: parent.width - refreshButton.width - parent.spacing
            spacing: Style.space(2)

            Text {
              text: "Git repositories"
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.heading
              font.bold: true
            }

            Text {
              width: parent.width
              text: root.scanning ? "Scanning…" : GitHygieneModel.summaryLine(root.summary)
              color: root.summary.attention ? Color.urgent : Qt.darker(Color.popups.text, 1.3)
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
          }

          Button {
            id: refreshButton
            bordered: true
            iconText: "󰑓"
            text: "Refresh"
            enabled: !root.scanning
            onClicked: root.requestScan()
          }
        }

        Text {
          visible: root.scanError !== "" || root.openError !== ""
          width: parent.width
          text: root.openError !== "" ? root.openError : root.scanError
          color: Color.urgent
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
        }

        PanelSeparator { width: parent.width }
      }

      Text {
        id: emptyLabel
        anchors.centerIn: repoList
        visible: root.scannedRepos.length === 0
        text: root.scanning ? "Discovering repositories…" : "No repositories found"
        color: Qt.darker(Color.popups.text, 1.35)
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      ListView {
        id: repoList
        anchors.top: panelHeader.bottom
        anchors.topMargin: Style.space(6)
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: helpText.top
        anchors.bottomMargin: Style.space(6)
        model: root.scannedRepos
        spacing: Style.space(4)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick

        delegate: Rectangle {
          id: repoRow
          required property var modelData
          required property int index
          readonly property bool selected: root.selectedIndex === index
          readonly property bool attention: GitHygieneModel.repoNeedsAttention(modelData)

          width: repoList.width
          height: Style.space(68)
          radius: Style.space(6)
          color: selected || rowMouse.containsMouse
            ? Style.hoverFillFor(Color.popups.text, Color.accent)
            : "transparent"
          border.width: selected ? 1 : 0
          border.color: Color.accent

          Text {
            id: repoName
            anchors.top: parent.top
            anchors.topMargin: Style.space(7)
            anchors.left: parent.left
            anchors.leftMargin: Style.space(9)
            anchors.right: openGlyph.left
            anchors.rightMargin: Style.space(8)
            text: GitHygieneModel.repoLabel(repoRow.modelData.path)
            color: repoRow.attention ? Color.urgent : Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
          }

          Text {
            anchors.top: repoName.bottom
            anchors.topMargin: Style.space(2)
            anchors.left: repoName.left
            anchors.right: openGlyph.left
            anchors.rightMargin: Style.space(8)
            text: GitHygieneModel.repoStatusLine(repoRow.modelData)
            color: Qt.darker(Color.popups.text, 1.25)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          Text {
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Style.space(6)
            anchors.left: repoName.left
            anchors.right: openGlyph.left
            anchors.rightMargin: Style.space(8)
            text: repoRow.modelData.path
            color: Qt.darker(Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideMiddle
          }

          Text {
            id: openGlyph
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            text: "󰉋"
            color: repoRow.selected || rowMouse.containsMouse ? Color.accent : Qt.darker(Color.popups.text, 1.35)
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          MouseArea {
            id: rowMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: root.selectedIndex = repoRow.index
            onClicked: root.openRepo(repoRow.modelData.path)
          }
        }
      }

      Text {
        id: helpText
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        text: "Wheel to scroll · ↑/↓ select · PgUp/PgDn page · Enter opens folder · R refreshes"
        color: Qt.darker(Color.popups.text, 1.45)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }
  }
}
