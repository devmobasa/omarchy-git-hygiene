const assert = require('node:assert/strict')
const model = require('../model/GitHygieneModel.js')

// ---- roots and cadence ------------------------------------------------------

assert.deepEqual(model.normalizeRoots(undefined, '/home/u'), ['/home/u/code'])
assert.deepEqual(model.normalizeRoots('~/work', '/home/u'), ['/home/u/work'])
assert.deepEqual(model.normalizeRoots(['~/a', '/abs/b', '', 'relative'], '/home/u'),
  ['/home/u/a', '/abs/b'], 'relative and empty roots are dropped')
assert.deepEqual(model.normalizeRoots(['~'], '/home/u'), ['/home/u'])

assert.equal(model.scanIntervalMs(undefined), 10 * 60000)
assert.equal(model.scanIntervalMs(0), 0, 'zero disables the interval scan')
assert.equal(model.scanIntervalMs(-5), 0)
assert.equal(model.scanIntervalMs(1.9), 60000)
assert.equal(model.scanIntervalMs('x'), 10 * 60000)

// ---- porcelain v2 parsing ---------------------------------------------------

const clean = [
  '# branch.oid 1234',
  '# branch.head master',
  '# branch.upstream origin/master',
  '# branch.ab +0 -0',
  ''
].join('\n')
const cleanStatus = model.parseStatus(clean)
assert.equal(model.isDirty(cleanStatus), false)
assert.equal(model.isUnpushed(cleanStatus), false)
assert.equal(cleanStatus.branch, 'master')
assert.equal(cleanStatus.hasUpstream, true)

const messy = [
  '# branch.oid 1234',
  '# branch.head feature',
  '# branch.upstream origin/feature',
  '# branch.ab +2 -1',
  '1 .M N... 100644 100644 100644 aaa bbb model/File.js',
  '1 M. N... 100644 100644 100644 aaa bbb staged.js',
  '1 MM N... 100644 100644 100644 aaa bbb both.js',
  '2 R. N... 100644 100644 100644 aaa bbb R100 new.js\told.js',
  'u UU N... 100644 100644 100644 100644 aaa bbb ccc conflict.js',
  '? untracked.txt',
  '? another.txt',
  ''
].join('\n')
const messyStatus = model.parseStatus(messy)
assert.equal(messyStatus.staged, 3, 'M., MM, and the rename are staged')
assert.equal(messyStatus.unstaged, 2, '.M and MM are unstaged')
assert.equal(messyStatus.unmerged, 1)
assert.equal(messyStatus.untracked, 2)
assert.equal(messyStatus.ahead, 2)
assert.equal(messyStatus.behind, 1)
assert.equal(model.isDirty(messyStatus), true)
assert.equal(model.isUnpushed(messyStatus), true)
assert.equal(model.repoNeedsAttention({ path: '/r/messy', status: messyStatus }), true)
assert.equal(model.repoStatusLine({ path: '/r/messy', status: messyStatus }),
  '3 staged · 2 modified · 1 conflicted · 2 untracked · 2 ahead · 1 behind · feature · 0 remotes')

// No upstream: never counted as unpushed (nothing to push to).
const noUpstream = model.parseStatus('# branch.head local\n')
assert.equal(noUpstream.hasUpstream, false)
assert.equal(model.isUnpushed(noUpstream), false)

assert.equal(model.parseStatus('').branch, '')
assert.equal(model.isDirty(model.parseStatus(null)), false)
assert.equal(model.repoStatusLine({ path: '/r/clean', status: cleanStatus }), 'Clean · master · 0 remotes')
assert.equal(model.repoStatusLine(null), 'Status unavailable')

const inventoryRepo = {
  path: '/r/omarchy',
  status: cleanStatus,
  remotes: ['origin', 'upstream'],
  localBranches: [
    { name: 'main', current: true, tracks: 'origin/main', onRemote: true, ahead: 0, behind: 0 },
    { name: 'feat/x', current: false, tracks: '', onRemote: false, ahead: 0, behind: 0 }
  ],
  remoteOnly: [{ remote: 'origin', name: 'dependabot/foo' }]
}
assert.equal(model.repoStatusLine(inventoryRepo),
  'Clean · master · 2 remotes · 1 local-only · 1 remote-only')
assert.equal(model.repoNeedsAttention(inventoryRepo), false)
const onlyInventory = model.summarize([inventoryRepo])
assert.equal(onlyInventory.attention, false)
assert.equal(onlyInventory.dirtyCount, 0)
assert.equal(onlyInventory.unpushedCount, 0)

// ---- summary ----------------------------------------------------------------

const summary = model.summarize([
  { path: '/home/u/code/zeta', status: messyStatus },
  { path: '/home/u/code/alpha', status: model.parseStatus('? x\n') },
  { path: '/home/u/code/clean', status: cleanStatus }
])
assert.equal(summary.total, 3)
assert.equal(summary.dirtyCount, 2)
assert.equal(summary.unpushedCount, 1)
assert.equal(summary.attention, true)
assert.deepEqual(summary.dirty, ['alpha', 'zeta'], 'stable sorted labels')

assert.equal(model.summaryLine(summary), '2 dirty (alpha, zeta) · 1 unpushed (zeta)')
assert.equal(model.summaryLine(model.summarize([{ path: '/a/b', status: cleanStatus }])),
  '1 repos clean')
assert.equal(model.summaryLine(model.summarize([])), 'No repos scanned yet')

const many = model.summarize([
  { path: '/r/a', status: model.parseStatus('? x\n') },
  { path: '/r/b', status: model.parseStatus('? x\n') },
  { path: '/r/c', status: model.parseStatus('? x\n') },
  { path: '/r/d', status: model.parseStatus('? x\n') }
])
assert.equal(model.summaryLine(many), '4 dirty (a, b, c, +1)')

// ---- repo discovery ---------------------------------------------------------

const cmd = model.findCommand(['/home/u/code', '/home/u/work'])
assert.equal(cmd[0], 'find')
assert.ok(cmd.indexOf('/home/u/code') === 1 && cmd.indexOf('/home/u/work') === 2)
assert.ok(cmd.indexOf('-maxdepth') !== -1)
assert.ok(cmd.indexOf('%h\\n') !== -1)

assert.deepEqual(model.parseFindOutput('/a/repo2\n/a/repo1\n/a/repo1\n\n'),
  ['/a/repo1', '/a/repo2'], 'deduplicated and sorted')
assert.deepEqual(model.parseFindOutput(''), [])

// ---- remotes and refs -------------------------------------------------------

assert.deepEqual(model.statusCommand('/r/a'),
  ['git', '-C', '/r/a', 'status', '--porcelain=v2', '--branch'])
assert.deepEqual(model.remoteCommand('/r/a'),
  ['git', '-C', '/r/a', 'remote'])
const refCmd = model.forEachRefCommand('/r/a')
assert.equal(refCmd[0], 'git')
assert.ok(refCmd.indexOf('for-each-ref') !== -1)
assert.ok(refCmd.indexOf('refs/heads') !== -1)
assert.ok(refCmd.indexOf('refs/remotes') !== -1)
assert.ok(refCmd.indexOf('%(refname)\t%(objectname:short)\t%(upstream)\t%(upstream:trackshort)') !== -1)

assert.deepEqual(model.parseRemotes('origin\nupstream\n\n'), ['origin', 'upstream'])
assert.deepEqual(model.parseRemotes(''), [])
assert.deepEqual(model.parseRemotes(null), [])

const refsText = [
  'refs/heads/main\tabc\trefs/remotes/origin/main\t[ahead 2]',
  'refs/heads/feat/x\tdef\t\t',
  'refs/heads/tracked-missing\tghi\trefs/remotes/origin/tracked-missing\t[gone]',
  'refs/heads/behindish\tbbb\trefs/remotes/origin/behindish\t[ahead 1, behind 3]',
  'refs/remotes/origin/main\tabc\t\t',
  'refs/remotes/origin/HEAD\txyz\t\t',
  'refs/remotes/origin/dependabot/foo\tzzz\t\t',
  'refs/remotes/origin/feat/x-not\tqqq\t\t',
  ''
].join('\n')
const refs = model.parseRefs(refsText, 'main')
assert.equal(refs.localBranches.length, 4)
const byName = {}
refs.localBranches.forEach(function (b) { byName[b.name] = b })
assert.equal(byName.main.current, true)
assert.equal(byName.main.tracks, 'origin/main')
assert.equal(byName.main.onRemote, true)
assert.equal(byName.main.ahead, 2)
assert.equal(byName.main.behind, 0)
assert.equal(byName['feat/x'].current, false)
assert.equal(byName['feat/x'].onRemote, false)
assert.equal(byName['feat/x'].tracks, '')
assert.equal(byName['tracked-missing'].onRemote, false)
assert.equal(byName['tracked-missing'].tracks, 'origin/tracked-missing')
assert.equal(byName['tracked-missing'].ahead, 0)
assert.equal(byName['tracked-missing'].behind, 0)
assert.equal(byName.behindish.ahead, 1)
assert.equal(byName.behindish.behind, 3)
assert.deepEqual(refs.remoteOnly, [
  { remote: 'origin', name: 'dependabot/foo' },
  { remote: 'origin', name: 'feat/x-not' }
])

const detached = model.parseRefs('refs/heads/main\tabc\t\t\n', '(detached)')
assert.equal(detached.localBranches[0].current, false)

const assembled = model.assembleRepo(
  '/r/a',
  model.parseStatus('# branch.head main\n'),
  ['origin'],
  refs
)
assert.equal(assembled.path, '/r/a')
assert.deepEqual(assembled.remotes, ['origin'])
assert.equal(assembled.status.branch, 'main')
assert.equal(assembled.localBranches.length, 4)
assert.equal(model.emptyRepo('/r/b').status, null)
assert.deepEqual(model.emptyRepo('/r/b').remotes, [])

assert.deepEqual(model.fetchCommand('/r/a'),
  ['git', '-C', '/r/a', 'fetch', '--all', '--prune'])
assert.equal(model.fetchOnScanEnabled(undefined), false)
assert.equal(model.fetchOnScanEnabled('Off'), false)
assert.equal(model.fetchOnScanEnabled('On'), true)

const withFetchError = model.assembleRepo('/r/a', cleanStatus, ['origin'], refs, 'auth failed')
assert.equal(withFetchError.fetchError, 'auth failed')
assert.equal(model.assembleRepo('/r/a', cleanStatus, ['origin'], refs).fetchError, '')

console.log('ok - git hygiene model')
