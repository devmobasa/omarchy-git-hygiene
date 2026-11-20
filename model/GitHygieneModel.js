// Git repo hygiene model. Loaded by both the QML widget and the Node test
// harness, so it must stay dependency-free.
//
// Input per repo is `git status --porcelain=v2 --branch` (a stable,
// documented format). A repo is "dirty" when it has staged, unstaged,
// unmerged, or untracked entries; "unpushed" when branch.ab reports ahead
// of upstream. A branch with no upstream is reported as such, never counted
// as unpushed (there is nothing to push to).

var DEFAULT_ROOTS = ["~/code"]
var DEFAULT_SCAN_MINUTES = 10
var MAX_DEPTH = 3

function normalizeRoots(value, home) {
  var list = value
  if (typeof list === "string") list = [list]
  if (!list || typeof list.length !== "number" || list.length === 0) list = DEFAULT_ROOTS
  var roots = []
  for (var i = 0; i < list.length; i++) {
    var root = String(list[i] == null ? "" : list[i]).trim()
    if (root.length === 0) continue
    if (root === "~") root = String(home || "")
    else if (root.indexOf("~/") === 0) root = String(home || "") + root.slice(1)
    if (root.indexOf("/") === 0) roots.push(root)
  }
  return roots
}

function scanIntervalMs(value) {
  var minutes = Number(value)
  if (!isFinite(minutes)) minutes = DEFAULT_SCAN_MINUTES
  if (minutes <= 0) return 0
  return Math.min(1440, Math.max(1, Math.floor(minutes))) * 60000
}

// Parse one repo's porcelain v2 output.
function parseStatus(text) {
  var lines = String(text == null ? "" : text).split("\n")
  var status = {
    branch: "",
    hasUpstream: false,
    ahead: 0,
    behind: 0,
    staged: 0,
    unstaged: 0,
    unmerged: 0,
    untracked: 0
  }
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.indexOf("# branch.head ") === 0) {
      status.branch = line.slice("# branch.head ".length)
    } else if (line.indexOf("# branch.upstream ") === 0) {
      status.hasUpstream = true
    } else if (line.indexOf("# branch.ab ") === 0) {
      var match = /^# branch\.ab \+(\d+) -(\d+)$/.exec(line)
      if (match) {
        status.ahead = Number(match[1])
        status.behind = Number(match[2])
      }
    } else if (line.indexOf("1 ") === 0 || line.indexOf("2 ") === 0) {
      var xy = line.slice(2, 4)
      if (xy.charAt(0) !== ".") status.staged += 1
      if (xy.charAt(1) !== ".") status.unstaged += 1
    } else if (line.indexOf("u ") === 0) {
      status.unmerged += 1
    } else if (line.indexOf("? ") === 0) {
      status.untracked += 1
    }
  }
  return status
}

function isDirty(status) {
  return status.staged + status.unstaged + status.unmerged + status.untracked > 0
}

function isUnpushed(status) {
  return status.hasUpstream && status.ahead > 0
}

function repoLabel(path) {
  var parts = String(path == null ? "" : path).split("/")
  while (parts.length > 0 && parts[parts.length - 1] === "") parts.pop()
  return parts.length > 0 ? parts[parts.length - 1] : ""
}

function repoNeedsAttention(repo) {
  return !!(repo && repo.status && (isDirty(repo.status) || isUnpushed(repo.status)))
}

function countLocalOnly(branches) {
  var list = branches && typeof branches.length === "number" ? branches : []
  var n = 0
  for (var i = 0; i < list.length; i++) {
    if (list[i] && list[i].onRemote !== true) n += 1
  }
  return n
}

function repoStatusLine(repo) {
  if (!repo || !repo.status) return "Status unavailable"
  var status = repo.status
  var parts = []
  if (status.staged > 0) parts.push(status.staged + " staged")
  if (status.unstaged > 0) parts.push(status.unstaged + " modified")
  if (status.unmerged > 0) parts.push(status.unmerged + " conflicted")
  if (status.untracked > 0) parts.push(status.untracked + " untracked")
  if (status.ahead > 0) parts.push(status.ahead + " ahead")
  if (status.behind > 0) parts.push(status.behind + " behind")
  if (parts.length === 0) parts.push("Clean")
  if (status.branch) parts.push(status.branch)
  var remoteCount = repo.remotes && typeof repo.remotes.length === "number" ? repo.remotes.length : 0
  parts.push(remoteCount === 1 ? "1 remote" : remoteCount + " remotes")
  var localOnly = countLocalOnly(repo.localBranches)
  if (localOnly > 0) parts.push(localOnly + " local-only")
  var remoteOnly = repo.remoteOnly && typeof repo.remoteOnly.length === "number" ? repo.remoteOnly.length : 0
  if (remoteOnly > 0) parts.push(remoteOnly + " remote-only")
  return parts.join(" · ")
}

// Summarize scanned repos into the badge state; attention lists are sorted
// by label for a stable display.
function summarize(repos) {
  var list = repos && typeof repos.length === "number" ? repos : []
  var dirty = []
  var unpushed = []
  for (var i = 0; i < list.length; i++) {
    var repo = list[i]
    if (!repo || !repo.status) continue
    if (isDirty(repo.status)) dirty.push(repoLabel(repo.path))
    if (isUnpushed(repo.status)) unpushed.push(repoLabel(repo.path))
  }
  dirty.sort()
  unpushed.sort()
  return {
    total: list.length,
    dirtyCount: dirty.length,
    unpushedCount: unpushed.length,
    attention: dirty.length + unpushed.length > 0,
    dirty: dirty,
    unpushed: unpushed
  }
}

// Tooltip line: "3 dirty (nexus, dots, +1) · 1 unpushed (game-mode)".
function summaryLine(summary) {
  if (!summary || summary.total === 0) return "No repos scanned yet"
  if (!summary.attention) return summary.total + " repos clean"
  function names(list) {
    if (list.length === 0) return ""
    var shown = list.slice(0, 3).join(", ")
    if (list.length > 3) shown += ", +" + (list.length - 3)
    return " (" + shown + ")"
  }
  var parts = []
  if (summary.dirtyCount > 0) parts.push(summary.dirtyCount + " dirty" + names(summary.dirty))
  if (summary.unpushedCount > 0) parts.push(summary.unpushedCount + " unpushed" + names(summary.unpushed))
  return parts.join(" · ")
}

// The find invocation that enumerates repos under the roots: .git may be a
// directory (normal clone) or a file (worktree/submodule).
function findCommand(roots) {
  return ["find"].concat(roots, [
    "-maxdepth", String(MAX_DEPTH), "-name", ".git",
    "(", "-type", "d", "-o", "-type", "f", ")", "-printf", "%h\\n"
  ])
}

function parseFindOutput(text) {
  var lines = String(text == null ? "" : text).split("\n")
  var repos = []
  var seen = {}
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line.length === 0 || seen[line]) continue
    seen[line] = true
    repos.push(line)
  }
  repos.sort()
  return repos
}

var REF_FORMAT = "%(refname)\t%(objectname:short)\t%(upstream)\t%(upstream:trackshort)"

function statusCommand(path) {
  return ["git", "-C", String(path || ""), "status", "--porcelain=v2", "--branch"]
}

function remoteCommand(path) {
  return ["git", "-C", String(path || ""), "remote"]
}

function forEachRefCommand(path) {
  return ["git", "-C", String(path || ""), "for-each-ref", "--format", REF_FORMAT,
    "refs/heads", "refs/remotes"]
}

function fetchCommand(path) {
  return ["git", "-C", String(path || ""), "fetch", "--all", "--prune"]
}

function fetchOnScanEnabled(value) {
  return String(value == null ? "Off" : value) === "On"
}

function parseRemotes(text) {
  var lines = String(text == null ? "" : text).split("\n")
  var remotes = []
  for (var i = 0; i < lines.length; i++) {
    var name = lines[i].trim()
    if (name.length === 0) continue
    remotes.push(name)
  }
  return remotes
}

function shortRef(ref) {
  var value = String(ref == null ? "" : ref)
  if (value.indexOf("refs/remotes/") === 0) return value.slice("refs/remotes/".length)
  if (value.indexOf("refs/heads/") === 0) return value.slice("refs/heads/".length)
  return value
}

function parseTrackshort(value) {
  var text = String(value == null ? "" : value)
  var ahead = 0
  var behind = 0
  var aheadMatch = /ahead (\d+)/.exec(text)
  var behindMatch = /behind (\d+)/.exec(text)
  if (aheadMatch) ahead = Number(aheadMatch[1])
  if (behindMatch) behind = Number(behindMatch[1])
  return { ahead: ahead, behind: behind }
}

function parseRefs(text, currentBranch) {
  var lines = String(text == null ? "" : text).split("\n")
  var localByName = {}
  var remoteHeads = []
  var current = String(currentBranch == null ? "" : currentBranch)
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.length === 0) continue
    var parts = line.split("\t")
    var refname = parts[0] || ""
    var upstream = parts.length > 2 ? parts[2] : ""
    var track = parts.length > 3 ? parts[3] : ""
    if (refname.indexOf("refs/heads/") === 0) {
      var name = refname.slice("refs/heads/".length)
      var counts = parseTrackshort(track)
      localByName[name] = {
        name: name,
        current: name === current,
        tracks: shortRef(upstream),
        onRemote: false,
        ahead: counts.ahead,
        behind: counts.behind
      }
    } else if (refname.indexOf("refs/remotes/") === 0) {
      var rest = refname.slice("refs/remotes/".length)
      var slash = rest.indexOf("/")
      if (slash <= 0) continue
      var remote = rest.slice(0, slash)
      var remoteName = rest.slice(slash + 1)
      if (remoteName === "HEAD") continue
      remoteHeads.push({ remote: remote, name: remoteName })
    }
  }
  var remoteNames = {}
  for (var r = 0; r < remoteHeads.length; r++) remoteNames[remoteHeads[r].name] = true
  var localBranches = []
  for (var key in localByName) {
    if (!Object.prototype.hasOwnProperty.call(localByName, key)) continue
    localByName[key].onRemote = remoteNames[key] === true
    localBranches.push(localByName[key])
  }
  localBranches.sort(function (a, b) {
    if (a.name < b.name) return -1
    if (a.name > b.name) return 1
    return 0
  })
  var remoteOnly = []
  for (var n = 0; n < remoteHeads.length; n++) {
    if (localByName[remoteHeads[n].name]) continue
    remoteOnly.push(remoteHeads[n])
  }
  remoteOnly.sort(function (a, b) {
    var left = a.remote + "/" + a.name
    var right = b.remote + "/" + b.name
    if (left < right) return -1
    if (left > right) return 1
    return 0
  })
  return { localBranches: localBranches, remoteOnly: remoteOnly }
}

function emptyRepo(path, fetchError) {
  return {
    path: String(path || ""),
    remotes: [],
    status: null,
    localBranches: [],
    remoteOnly: [],
    fetchError: String(fetchError || "")
  }
}

function assembleRepo(path, status, remotes, refs, fetchError) {
  var parsed = refs && typeof refs === "object" ? refs : { localBranches: [], remoteOnly: [] }
  return {
    path: String(path || ""),
    remotes: remotes && typeof remotes.length === "number" ? remotes : [],
    status: status || null,
    localBranches: parsed.localBranches || [],
    remoteOnly: parsed.remoteOnly || [],
    fetchError: String(fetchError || "")
  }
}

if (typeof module !== "undefined") {
  module.exports = {
    DEFAULT_ROOTS: DEFAULT_ROOTS,
    DEFAULT_SCAN_MINUTES: DEFAULT_SCAN_MINUTES,
    normalizeRoots: normalizeRoots,
    scanIntervalMs: scanIntervalMs,
    parseStatus: parseStatus,
    isDirty: isDirty,
    isUnpushed: isUnpushed,
    repoLabel: repoLabel,
    repoNeedsAttention: repoNeedsAttention,
    repoStatusLine: repoStatusLine,
    summarize: summarize,
    summaryLine: summaryLine,
    findCommand: findCommand,
    parseFindOutput: parseFindOutput,
    statusCommand: statusCommand,
    remoteCommand: remoteCommand,
    forEachRefCommand: forEachRefCommand,
    parseRemotes: parseRemotes,
    parseRefs: parseRefs,
    emptyRepo: emptyRepo,
    assembleRepo: assembleRepo,
    fetchCommand: fetchCommand,
    fetchOnScanEnabled: fetchOnScanEnabled
  }
}
