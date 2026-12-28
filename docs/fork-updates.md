# Updates for the Windows x64 fork

[The update workflow](https://github.com/Xopoko/WinRust/actions/workflows/fork-update.yml) checks `HuhDept/WinRust` at 00:17, 06:17, 12:17 and 18:17 UTC. It also runs on pushes to the fork's main branch that affect the build. Use **Run workflow** on main to rebuild on demand.

- A clean merge keeps both parents. The fork retains its workflows, update client and sync scripts. A conflict stops the run before publication.
- Separate Windows runners test the candidate and build the nine components of this installation. They have no repository write permission. Only a successful run can publish its merge. Publication re-creates the tested commit, checks the current branch tip and never forces a push.
- The x64 artifact lasts 30 days. It contains the nine executables, without the upstream installer. The client accepts only the expected repository, workflow, branch and event. It checks commit ancestry, archive digest, size, file names and Defender results.
- Source updates leave the local checkout alone. Use `git pull --ff-only origin main` from a clean checkout to pick up the published changes. A failed run links to the failing job.

## Checking a resolved conflict

Only an actual Git conflict produces the `Upstream merge conflict` annotation. Its message identifies the two commit hashes. On a PC with an optional, separately registered, limited task named `WinRust Fork Conflict`, the checker verifies the failed plan, the run's source and the current fork tip. It then writes the two hashes and the run ID to `merge-request.json` in the local client directory and starts the task on demand. A check with `-CheckOnly` never starts it. Network failures, build errors and failed tests do not emit the conflict signal.

Start from the current `origin/main` in a separate worktree. Merge `upstream/main` with `git merge --no-ff --no-commit`. Inspect the base and both sides of each conflict. Keep the fork's workflows and update scripts exactly as they were on the first parent. Review the complete staged diff and make one merge commit with both parents. Run the relevant tests before submitting.

From that worktree, submit the merge for validation on the fork.

```powershell
$sha = git rev-parse HEAD
git push origin "${sha}:refs/heads/sync-review/$sha"
if ($LASTEXITCODE -eq 0) {
    gh workflow run fork-update.yml -R Xopoko/WinRust --ref main -f "resolution=$sha"
}
```

Only the fork owner can submit a resolution. The workflow verifies the branch, both parents and protected files, builds the exact commit and runs the Windows tests. Publication checks the commit and the tip of main again. If main advanced, redo the merge from the new tip. For a failed build, make a corrected two-parent merge and submit its new SHA. After confirming publication, remove only the temporary branch created for that check.

Run `python3 scripts/fork/test_candidate.py` with Git and Bash to exercise the publication checks against disposable local repositories.

## Desktop checker

The repository variable `FORK_AUTO_UPDATE=off` pauses scheduled synchronization. Set it to `on` to resume. Manual runs and checks on pushes stay available.

The checker requires an existing matching nine-component installation, PowerShell 7, GitHub CLI signed in to github.com, .NET Framework 4 and Microsoft Defender. Register from a reviewed checkout in a regular PowerShell 7 session. Supply the actual 40-character commit of the installed binaries. Registration records the current file hashes on first use.

```powershell
pwsh -NoProfile -File scripts/fork/client/Register.ps1 -Installed <installed-commit>
```

The **WinRust Fork Update** task runs hourly as the signed-in user. Start **Проверить обновления WinRust** from the Start menu for a manual check. **Позже** defers reminders for 24 hours. Closing the notification also defers it. Only **Установить** requests elevation. Close Settings first. The bar and desktop restart. The other programs use the new files next time they start.

The transaction checks the installed hashes before replacing files. It keeps previous files beside the executables and attempts to restore them if the shell cannot start. The user-profile widget is handled separately without elevation. Settings, associations and the system installer are left untouched. The official WinRust updater serves upstream packages and should not be used to update this fork.

The client lives in `%LOCALAPPDATA%\WinRust-Fork`. Inspect `updates.log` and `state.json` there. Client scripts are never taken from an update archive. To update the checker itself, review its changes and rerun registration. To stop automatic checks, disable the task in Windows Task Scheduler. To resume, enable it again.

## Verification

```powershell
pwsh -NoProfile -File scripts/fork/client/Test-Update.ps1
& "$env:LOCALAPPDATA\WinRust-Fork\WinRustUpdate.exe" -CheckOnly
```

The first command exercises eligibility and archive validation with local fixtures. The second runs a live discovery check without prompting or installing.
