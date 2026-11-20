# Git Hygiene

A bar badge for [Omarchy](https://omarchy.org) v4 that counts dirty and
unpushed git repos across your project roots — so uncommitted work and
never-pushed commits stop hiding.

The `󰊢` chip takes the bar's active color when repos need attention and
dims when everything is clean. The tooltip names the offenders
(`2 dirty (nexus, dots) · 1 unpushed (game-mode)`). Click the chip to
browse; click a row to open that folder.

Each repo line also shows remote count, and local-only / remote-only
branch counts when those are non-zero. Those extra facts do not light the
chip. A branch with no upstream is never counted as unpushed.

Enter or click drills into a repo (remotes, local branches, remote-only
branches). `o` opens the folder. Esc or `h` on the detail view returns to
the list.

## Install

```sh
omarchy plugin add https://github.com/devmobasa/omarchy-git-hygiene --enable
```

## Settings

Inline on the bar layout entry (`omarchy bar set community.git-hygiene <key> <value> --json`):

| Key | Default | Meaning |
| --- | --- | --- |
| `roots` | `["~/code"]` | Directories scanned (3 levels deep) for repos |
| `scanIntervalMinutes` | `10` | Ambient rescan cadence; `0` scans only on click |
| `fetchOnScan` | `Off` | `On` runs `git fetch --all --prune` before each repo's local scan |

The list has Fetch all. The detail view has Fetch for that repo. Interval
scans do not fetch unless `fetchOnScan` is `On`. Fetch never prompts for
credentials (`GIT_TERMINAL_PROMPT=0`).

## Scripting

```sh
omarchy-shell community.git-hygiene scan     # trigger a rescan
omarchy-shell community.git-hygiene status   # summary JSON
```

## Tests

```sh
OMARCHY_PATH=/path/to/omarchy ./test/all
```

## License

[MIT](LICENSE)
