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
  property string panelLevel: "list"
  property string detailPath: ""
  property int detailBranchIndex: 0
  property bool fetchThisScan: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Omarchy Button.iconSize defaults to Style.font.icon, taller than the
  // body label. Header actions share this height so an icon cannot lift
  // one control off its neighbors. Same pattern as omarchy.reminders.
  readonly property real headerControlHeight: Math.max(
    Style.space(34), Style.font.body + Style.spacing.controlPaddingY * 2)

  function open() {
    opened = true
    panelLevel = "list"
    selectedIndex = scannedRepos.length > 0 ? 0 : -1
    requestScan()
    Qt.callLater(ensureSelectionVisible)
  }

  function close() {
    opened = false
    panelLevel = "list"
  }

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

  function drillIn(index) {
    if (index < 0 || index >= scannedRepos.length) return
    selectedIndex = index
    detailPath = scannedRepos[index].path
    detailBranchIndex = 0
    panelLevel = "detail"
  }

  function backToList() {
    panelLevel = "list"
    detailPath = ""
    Qt.callLater(ensureSelectionVisible)
  }

  function openSelected() {
    if (panelLevel === "detail") return
    drillIn(selectedIndex)
  }

  function openSelectedFolder() {
    if (selectedIndex >= 0 && selectedIndex < scannedRepos.length)
      openRepo(scannedRepos[selectedIndex].path)
  }

  function currentRepo() {
    if (selectedIndex < 0 || selectedIndex >= scannedRepos.length) return null
    return scannedRepos[selectedIndex]
  }

  function currentBranches() {
    var repo = currentRepo()
    if (!repo || !repo.localBranches) return []
    return repo.localBranches
  }

  function moveBranchSelection(delta) {
    var branches = currentBranches()
    if (branches.length === 0) return
    detailBranchIndex = Math.max(0, Math.min(branches.length - 1,
      (detailBranchIndex < 0 ? 0 : detailBranchIndex) + delta))
  }

  function branchAnnotation(branch) {
    if (!branch) return ""
    var parts = []
    if (branch.tracks) parts.push("tracks " + branch.tracks)
    else if (branch.onRemote !== true) parts.push("local-only")
    if (branch.ahead > 0) parts.push(branch.ahead + " ahead")
    if (branch.behind > 0) parts.push(branch.behind + " behind")
    return parts.join(" · ")
  }

  function restoreDetailAfterScan() {
    if (panelLevel !== "detail" || detailPath === "") return
    var found = -1
    for (var i = 0; i < scannedRepos.length; i++) {
      if (scannedRepos[i].path === detailPath) { found = i; break }
    }
    if (found < 0) {
      backToList()
      return
    }
    selectedIndex = found
    var branches = currentBranches()
    if (detailBranchIndex >= branches.length)
      detailBranchIndex = Math.max(0, branches.length - 1)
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
    fetchThisScan = GitHygieneModel.fetchOnScanEnabled(setting("fetchOnScan", "Off"))
    gitProcess.replacePath = ""
    findProcess.command = GitHygieneModel.findCommand(roots)
    runProcess(findProcess)
  }

  function requestFetchAll() {
    if (scanning) return
    var paths = []
    for (var i = 0; i < scannedRepos.length; i++) paths.push(scannedRepos[i].path)
    scanning = true
    scanError = ""
    fetchThisScan = true
    gitProcess.replacePath = ""
    if (paths.length === 0) {
      findProcess.command = GitHygieneModel.findCommand(roots)
      runProcess(findProcess)
      return
    }
    pendingRepos = paths
    scannedRepos = []
    scanNextRepo()
  }

  function requestFetchRepo(path) {
    if (scanning || !path) return
    scanning = true
    scanError = ""
    fetchThisScan = true
    gitProcess.replacePath = path
    pendingRepos = [path]
    scanNextRepo()
  }

  function elideGitError(text) {
    var value = String(text || "").replace(/\s+/g, " ").trim()
    return value.length > 140 ? value.substring(0, 137) + "…" : value
  }

  function commitRepo(repo) {
    if (gitProcess.replacePath !== "") {
      var next = []
      var found = false
      for (var i = 0; i < scannedRepos.length; i++) {
        if (scannedRepos[i].path === gitProcess.replacePath) {
          next.push(repo)
          found = true
        } else {
          next.push(scannedRepos[i])
        }
      }
      if (!found) next.push(repo)
      scannedRepos = next
      gitProcess.replacePath = ""
      finishScan("")
      return
    }
    scannedRepos = scannedRepos.concat([repo])
    scanNextRepo()
  }

  function finishScan(message) {
    scanning = false
    scanError = message || ""
    summary = GitHygieneModel.summarize(scannedRepos)
    restoreDetailAfterScan()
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
    gitProcess.draftFetchError = ""
    if (fetchThisScan) startGit("fetch", GitHygieneModel.fetchCommand(next))
    else startGit("status", GitHygieneModel.statusCommand(next))
  }

  function startGit(phase, command) {
    gitProcess.phase = phase
    gitProcess.command = command
    Qt.callLater(function () { root.runProcess(gitProcess) })
  }

  function handleGitExit(exitCode, text, stderrText) {
    var phase = gitProcess.phase
    if (phase === "fetch") {
      gitProcess.draftFetchError = exitCode !== 0
        ? root.elideGitError(stderrText || text || "git fetch failed")
        : ""
      startGit("status", GitHygieneModel.statusCommand(gitProcess.repoPath))
      return
    }
    if (phase === "status") {
      if (exitCode !== 0) {
        root.commitRepo(GitHygieneModel.emptyRepo(gitProcess.repoPath, gitProcess.draftFetchError))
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
    root.commitRepo(GitHygieneModel.assembleRepo(
      gitProcess.repoPath, status, gitProcess.draftRemotes, refs, gitProcess.draftFetchError))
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
    property string draftFetchError: ""
    property string replacePath: ""
    command: ["git", "--version"]
    environment: ({ GIT_TERMINAL_PROMPT: "0" })
    onRunningChanged: if (!running && !exitSeen) root.finishScan("git could not be started")

    stdout: StdioCollector {
      id: gitStdout
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: gitStderr
      waitForEnd: true
    }

    onExited: function (exitCode) {
      exitSeen = true
      root.handleGitExit(exitCode, String(gitStdout.text || ""), String(gitStderr.text || ""))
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
        var detail = root.panelLevel === "detail"
        if (event.key === Qt.Key_Escape) {
          if (detail) root.backToList()
          else root.close()
        } else if (event.text === "h" && detail) {
          root.backToList()
        } else if (event.text === "o") {
          root.openSelectedFolder()
        } else if (event.key === Qt.Key_Down || event.text === "j") {
          if (detail) root.moveBranchSelection(1)
          else root.moveSelection(1)
        } else if (event.key === Qt.Key_Up || event.text === "k") {
          if (detail) root.moveBranchSelection(-1)
          else root.moveSelection(-1)
        } else if (event.key === Qt.Key_PageDown) {
          if (!detail) root.pageSelection(1)
        } else if (event.key === Qt.Key_PageUp) {
          if (!detail) root.pageSelection(-1)
        } else if (event.key === Qt.Key_Home) {
          if (detail) root.detailBranchIndex = 0
          else {
            root.selectedIndex = root.scannedRepos.length > 0 ? 0 : -1
            root.ensureSelectionVisible()
          }
        } else if (event.key === Qt.Key_End) {
          if (detail) {
            var branches = root.currentBranches()
            root.detailBranchIndex = Math.max(0, branches.length - 1)
          } else {
            root.selectedIndex = root.scannedRepos.length - 1
            root.ensureSelectionVisible()
          }
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
          if (!detail) root.openSelected()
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

        Item {
          width: parent.width
          implicitHeight: Math.max(headerTitles.implicitHeight, headerActions.implicitHeight)

          Column {
            id: headerTitles
            anchors.left: parent.left
            anchors.right: headerActions.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              width: parent.width
              text: root.panelLevel === "detail" && root.currentRepo()
                ? GitHygieneModel.repoLabel(root.currentRepo().path)
                : "Git repositories"
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.heading
              font.bold: true
              elide: Text.ElideRight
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

          Row {
            id: headerActions
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)

            Button {
              id: backButton
              visible: root.panelLevel === "detail"
              bordered: true
              iconText: "󰁍"
              text: "Back"
              iconSize: Style.font.body
              implicitHeight: root.headerControlHeight
              onClicked: root.backToList()
            }

            Button {
              id: openFolderButton
              visible: root.panelLevel === "detail"
              bordered: true
              iconText: "󰉋"
              text: "Open"
              iconSize: Style.font.body
              implicitHeight: root.headerControlHeight
              onClicked: root.openSelectedFolder()
            }

            Button {
              id: fetchAllButton
              visible: root.panelLevel === "list"
              bordered: true
              iconText: "󰓦"
              text: "Fetch all"
              iconSize: Style.font.body
              implicitHeight: root.headerControlHeight
              enabled: !root.scanning
              onClicked: root.requestFetchAll()
            }

            Button {
              id: fetchRepoButton
              visible: root.panelLevel === "detail"
              bordered: true
              iconText: "󰓦"
              text: "Fetch"
              iconSize: Style.font.body
              implicitHeight: root.headerControlHeight
              enabled: !root.scanning && root.currentRepo() !== null
              onClicked: {
                var repo = root.currentRepo()
                if (repo) root.requestFetchRepo(repo.path)
              }
            }

            Button {
              id: refreshButton
              bordered: true
              iconText: "󰑓"
              text: "Refresh"
              iconSize: Style.font.body
              implicitHeight: root.headerControlHeight
              enabled: !root.scanning
              onClicked: root.requestScan()
            }
          }
        }

        Text {
          visible: root.scanError !== "" || root.openError !== ""
            || (root.currentRepo() && root.currentRepo().fetchError)
          width: parent.width
          text: root.openError !== ""
            ? root.openError
            : (root.scanError !== ""
              ? root.scanError
              : (root.currentRepo() && root.currentRepo().fetchError
                ? root.currentRepo().fetchError
                : ""))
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
        visible: root.panelLevel === "list" && root.scannedRepos.length === 0
        text: root.scanning ? "Discovering repositories…" : "No repositories found"
        color: Qt.darker(Color.popups.text, 1.35)
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      ListView {
        id: repoList
        visible: root.panelLevel === "list"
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
            text: (repoRow.modelData.fetchError ? "Fetch failed · " : "")
              + GitHygieneModel.repoStatusLine(repoRow.modelData)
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
            onClicked: root.drillIn(repoRow.index)
          }
        }
      }

      Flickable {
        id: detailView
        visible: root.panelLevel === "detail"
        anchors.top: panelHeader.bottom
        anchors.topMargin: Style.space(6)
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: helpText.top
        anchors.bottomMargin: Style.space(6)
        clip: true
        contentWidth: width
        contentHeight: detailColumn.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick

        Column {
          id: detailColumn
          width: detailView.width
          spacing: Style.space(8)

          Text {
            width: parent.width
            visible: root.currentRepo() !== null
            text: root.currentRepo()
              ? GitHygieneModel.repoStatusLine(root.currentRepo())
              : ""
            color: Qt.darker(Color.popups.text, 1.25)
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          Text {
            visible: root.currentRepo() && root.currentRepo().remotes && root.currentRepo().remotes.length > 0
            text: "Remotes"
            color: Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
          }

          Repeater {
            model: root.currentRepo() && root.currentRepo().remotes ? root.currentRepo().remotes : []
            Text {
              required property var modelData
              width: detailColumn.width
              text: String(modelData)
              color: Qt.darker(Color.popups.text, 1.2)
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
            }
          }

          Text {
            visible: root.currentBranches().length > 0
            text: "Local branches"
            color: Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
          }

          Repeater {
            model: root.currentBranches()
            Rectangle {
              required property var modelData
              required property int index
              width: detailColumn.width
              height: Style.space(48)
              radius: Style.space(6)
              color: root.detailBranchIndex === index
                ? Style.hoverFillFor(Color.popups.text, Color.accent)
                : "transparent"
              border.width: root.detailBranchIndex === index ? 1 : 0
              border.color: Color.accent

              Text {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: Style.space(6)
                anchors.leftMargin: Style.space(8)
                anchors.rightMargin: Style.space(8)
                text: (modelData.current ? "* " : "") + modelData.name
                color: Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                elide: Text.ElideRight
              }

              Text {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Style.space(6)
                anchors.leftMargin: Style.space(8)
                anchors.rightMargin: Style.space(8)
                text: root.branchAnnotation(modelData)
                color: Qt.darker(Color.popups.text, 1.3)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }
            }
          }

          Text {
            visible: root.currentRepo() && root.currentRepo().remoteOnly && root.currentRepo().remoteOnly.length > 0
            text: "Remote-only"
            color: Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
          }

          Repeater {
            model: root.currentRepo() && root.currentRepo().remoteOnly ? root.currentRepo().remoteOnly : []
            Text {
              required property var modelData
              width: detailColumn.width
              text: modelData.remote + "/" + modelData.name
              color: Qt.darker(Color.popups.text, 1.2)
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
            }
          }
        }
      }

      Text {
        id: helpText
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        text: root.panelLevel === "detail"
          ? "Esc/h back · o opens folder · R refreshes"
          : "Wheel to scroll · ↑/↓ select · Enter opens repo · o opens folder · R refreshes"
        color: Qt.darker(Color.popups.text, 1.45)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }
  }
}
