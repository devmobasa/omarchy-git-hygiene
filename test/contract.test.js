const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.resolve(__dirname, '..')
function read(relative) {
  return fs.readFileSync(path.join(root, relative), 'utf8')
}

const manifest = JSON.parse(read('manifest.json'))
assert.equal(manifest.schemaVersion, 1)
assert.equal(manifest.id, 'community.git-hygiene')
assert.deepEqual(manifest.kinds, ['bar-widget'])
assert.equal(manifest.entryPoints.barWidget, 'GitHygieneWidget.qml')
assert.equal(manifest.license, 'MIT')
assert.match(read('LICENSE'), /MIT License/)

const widget = read('GitHygieneWidget.qml')

// Bar-widget contract.
assert.match(widget, /^BarWidget \{/m)
assert.match(widget, /moduleName: "community\.git-hygiene"/)
assert.match(widget, /implicitWidth: button\.implicitWidth/)
assert.match(widget, /bar: root\.bar/)

// Scan pipeline: everything parses through the tested model, and the git
// invocations are sequential (one reusable process), never a fan-out.
assert.match(widget, /GitHygieneModel\.findCommand/, 'discovery command built by the model')
assert.match(widget, /GitHygieneModel\.parseFindOutput/, 'discovery parses through the model')
assert.match(widget, /GitHygieneModel\.parseStatus/, 'status parses through the model')
assert.match(widget, /GitHygieneModel\.parseRemotes/, 'remotes parse through the model')
assert.match(widget, /GitHygieneModel\.parseRefs/, 'refs parse through the model')
assert.match(widget, /GitHygieneModel\.assembleRepo/, 'repo records assemble through the model')
assert.match(widget, /GitHygieneModel\.emptyRepo/, 'failed status uses emptyRepo')
assert.match(widget, /GitHygieneModel\.summarize/, 'the badge state comes from the model')
assert.match(widget, /GitHygieneModel\.normalizeRoots/, 'roots validate through the model')
assert.match(widget, /GitHygieneModel\.statusCommand/, 'status argv comes from the model')
assert.match(widget, /GitHygieneModel\.remoteCommand/, 'remote argv comes from the model')
assert.match(widget, /GitHygieneModel\.forEachRefCommand/, 'for-each-ref argv comes from the model')
assert.match(widget, /GitHygieneModel\.fetchCommand/, 'fetch argv comes from the model')
assert.match(widget, /GitHygieneModel\.fetchOnScanEnabled/, 'interval fetch is gated by the model')
assert.match(widget, /GIT_TERMINAL_PROMPT/)
assert.match(widget, /function requestFetchAll\(/)
assert.match(widget, /function requestFetchRepo\(/)
assert.doesNotMatch(widget, /"git", "-C", next, "status"/)
assert.equal((widget.match(/\bProcess\s*\{/g) || []).length, 3,
  'one find process, one reusable git process, and one fixed-argument folder opener')
assert.match(widget, /if \(scanning \|\| roots\.length === 0\) return/, 'scans are serialized')
assert.equal((widget.match(/could not be started/g) || []).length, 3,
  'all three processes have start-failure guards')

// Cadence: the interval is user-configurable, floored at one minute, and
// zero disables it entirely.
assert.match(widget, /running: root\.intervalMs > 0/)
assert.match(widget, /Math\.max\(60000, root\.intervalMs\)/)
assert.match(widget, /GitHygieneModel\.scanIntervalMs/)

assert.doesNotMatch(widget, /execDetached|bash -c|sh -c/)
assert.doesNotMatch(widget, /#[0-9a-fA-F]{6}/)

// Two-level panel: Enter/click drills in, o opens the folder, Esc/h on
// detail returns to the list. Folder paths still come only from the
// discovered repo list and never enter a shell.
assert.match(widget, /KeyboardPanel \{/)
assert.match(widget, /ListView \{/)
assert.match(widget, /Qt\.Key_PageDown/)
assert.match(widget, /Qt\.Key_PageUp/)
assert.match(widget, /function drillIn\(/)
assert.match(widget, /function backToList\(/)
assert.match(widget, /panelLevel/)
assert.match(widget, /event\.text === "o"/)
assert.match(widget, /event\.text === "h"/)
assert.match(widget, /onClicked: root\.drillIn\(/)
assert.match(widget, /\["xdg-open", path\]/)
assert.match(widget, /if \(!allowed\) return/)
assert.doesNotMatch(widget, /onClicked: root\.openRepo\(/)
assert.doesNotMatch(widget, /checkout/)

// Header actions share one height. Omarchy Button.iconSize defaults to
// Style.font.icon, which is taller than the body label, so a Refresh
// icon otherwise lifts that one control off the text-only buttons.
assert.match(widget, /headerControlHeight/)
assert.match(widget, /id: headerActions/)
assert.ok((widget.match(/implicitHeight: root\.headerControlHeight/g) || []).length >= 3,
  'header actions use the shared height')
assert.ok((widget.match(/iconSize: Style\.font\.body/g) || []).length >= 3,
  'header icons match the label size instead of Style.font.icon')

assert.match(widget, /IpcHandler \{/)
assert.match(widget, /target: "community\.git-hygiene"/)

console.log('ok - git hygiene contract')
