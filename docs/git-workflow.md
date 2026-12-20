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

**Setup.** Two documentation branches were created from the same `main` commit (`caaee32`).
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
git commit                                # completes the merge (d7c1e05)
git log --oneline --graph -n 6            # shows the two merge commits
```

**Prevention.** Keep branches short-lived, pull/merge `main` into the branch often, split large
files into sections owned by one change, and communicate when editing shared docs.

## Pull requests

Pull-request numbers, links and merge commits are recorded below once they exist on GitHub
(nothing here is claimed before it is verified online).

| PR | Branch | Status |
|---|---|---|
| #1 | `feature/health-endpoint` → `main` | _pending: GitHub remote not yet created_ |
| #2 | `feature/system-monitor` → `main` | _pending_ |

## Release

`git tag -a v1.0 -m "…"` on `main` after both PRs are merged and the deployment is verified,
then `git push origin v1.0`.
