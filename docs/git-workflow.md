# Git Workflow

## Branching model

* `main`: always deployable; release tags are cut from it.
* `feature/<name>`: one branch per feature, branched from `main`, merged back **through a
  GitHub pull request** after the tests pass.
* `docs/<name>`: short-lived documentation branches.

Commit messages follow the *Conventional Commits* style (`feat:`, `fix:`, `docs:`, `chore:`)
with a body explaining **why**.

| Branch | Purpose | Merged via |
|---|---|---|
| `feature/health-endpoint` | `/health` JSON endpoint with maintenance mode + tests; setup.sh verifies it | Pull request #1 |
| `feature/system-monitor` | `health_check.sh`, systemd timer, monitor.env; setup.sh installs them | Pull request #2 |
| `docs/verify-from-mac` | README §12: verification from the Mac | local merge (`--no-ff`) |
| `docs/verify-monitoring` | README §12: monitoring verification (conflicting) | local merge with conflict resolution |

The two feature branches were developed independently from the same base commit and touch
different hunks of `setup.sh` (checked beforehand with `git merge-tree`, which reported a
clean merge).

## Merge conflict (planned, real)

**Setup.** Two documentation branches were created from the same `main` commit (`fe9321e`, originally `caaee32`; see the note on commit IDs).
Both replaced the same line of `README.md` §12 ("From the Mac: `curl …`"): one with
Mac-side checks, the other with monitoring checks.

**Conflict.** After merging `docs/verify-from-mac` into `main`, merging `docs/verify-monitoring`
failed (real output in [`evidence/merge-conflict.txt`](evidence/merge-conflict.txt)):

```
$ git merge --no-ff docs/verify-monitoring
Auto-merging README.md
CONFLICT (content): Merge conflict in README.md
Automatic merge failed; fix conflicts and then commit the result.
$ git status --short
UU README.md
```

Git marked the region:

```
<<<<<<< HEAD
### From the Mac (through VirtualBox NAT)
...ssh/curl commands...
=======
### Monitoring and logs
...health_check / journalctl commands...
>>>>>>> docs/verify-monitoring
```

**Why it happened.** Both branches changed the *same lines* relative to the common ancestor,
so Git cannot know which version is correct (changes to different lines merge automatically).

**Resolution.** Both changes were wanted, so the resolved text keeps both subsections in a
logical order (Mac-side checks, then monitoring). Both sides had also shared the single closing
code fence that followed the conflicting region, so a fence was added after the first block.
Steps:

```bash
# edit README.md: keep both blocks, remove <<<<<<< ======= >>>>>>> markers, close each code block
grep -c '<<<<<<<\|>>>>>>>' README.md     # 0 → no markers left
git add README.md                         # mark as resolved
git commit                                # completes the merge (dac24fe, originally d7c1e05)
git log --oneline --graph -n 6            # shows the two merge commits
```

**Prevention.** Keep branches short-lived, pull/merge `main` into the branch often, split large
files into sections owned by one change, and communicate when editing shared docs.

## Pull requests

Both features were merged on GitHub through real pull requests (verified with
`gh pr list --state merged`):

| PR | Branch | Merge commit | Link |
|---|---|---|---|
| #1 feat: /health JSON endpoint with maintenance mode | `feature/health-endpoint` → `main` | `14a5cf4` | https://github.com/AaryanRai/devops-endterm/pull/1 |
| #2 feat: system monitor script and 5-minute systemd timer | `feature/system-monitor` → `main` | `5831516` | https://github.com/AaryanRai/devops-endterm/pull/2 |

Each PR description lists what changed and how it was tested. Before merging, both branches
were merged together in a temporary local worktree and the full test suite was run
(11 passed), and Gunicorn was started to serve `/health`.

## Note on commit IDs (history rewrites)

History was rewritten twice, and each rewrite changes every commit ID:

1. Before the first push, `git filter-branch --env-filter` set author and committer to the
   GitHub no-reply address instead of a personal e-mail.
2. After the v1.0 release, `git filter-branch --msg-filter` removed tool-attribution trailer
   lines from commit messages (one copy also appeared in `evidence/merge-conflict.txt`), and
   one unrelated local listener line was dropped from `evidence/05-network.txt`. Code and
   docs are unchanged. The annotated tag `v1.0` was recreated on the rewritten commit with
   the same message.

The rest of the captured evidence was left as it was, so it shows older IDs.
`merge-conflict.txt` shows the original IDs. `10-git.txt`, `pytest.txt` and
`release-v1.0.txt` show the IDs from after rewrite 1. Commit subjects did not change, so
`git log --oneline` matches any other commit.

| Original (`merge-conflict.txt`) | After rewrite 1 (`10-git.txt` etc.) | Current (on GitHub) | Commit |
|---|---|---|---|
| `caaee32` | `13effd4` | `fe9321e` | docs: add requirements matrix … (common ancestor) |
| `d8fbf95` | `10d729e` | `f87bdb5` | Merge branch docs/verify-from-mac |
| `d7c1e05` | `345227f` | `dac24fe` | Merge branch 'docs/verify-monitoring' (conflict resolution) |
| – | `c390e69` | `14a5cf4` | Merge pull request #1 |
| – | `bb4fff3` | `5831516` | Merge pull request #2 |
| – | `0fe5e74` | `8eb050f` | fix(setup): make validation robust before first server run |
| – | `a75b254` | `100dbc5` | fix: make repeated setup.sh runs fully idempotent |
| – | `37238da` | `c3fde61` | `v1.0` tag target |

## Release

`git tag -a v1.0 -m "…"` on `main` after both PRs are merged and the deployment is verified,
then `git push origin v1.0`.
