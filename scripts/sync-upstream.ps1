# Merge upstream source into the fork. Publishing and installation stay separate.
# Run from a clean main branch with Git 2.38+ and the Windows Rust toolchain.
[CmdletBinding()]
param([switch]$CheckOnly)

$ErrorActionPreference = 'Stop'
function Invoke-SourceGit {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw "Git failed: git $args" }
}

Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    if ((Invoke-SourceGit branch --show-current) -ne 'main') { throw 'Switch to main first.' }
    if (Invoke-SourceGit status --porcelain) { throw 'Commit or stash local changes first.' }
    foreach ($marker in 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-apply', 'rebase-merge') {
        if (Test-Path -LiteralPath (Invoke-SourceGit rev-parse --git-path $marker)) {
            throw 'Finish the previous Git operation first.'
        }
    }

    $source = 'https://github.com/HuhDept/WinRust.git'
    if ((Invoke-SourceGit remote) -notcontains 'upstream') {
        Invoke-SourceGit remote add -t main upstream $source
    }
    $url = Invoke-SourceGit remote get-url upstream
    if ($url -notmatch '^(https://github\.com/|git@github\.com:)HuhDept/WinRust(\.git)?/?$') {
        throw 'Check the upstream URL. Expected HuhDept/WinRust.'
    }
    Invoke-SourceGit fetch --no-tags origin refs/heads/main:refs/remotes/origin/main
    Invoke-SourceGit fetch --no-tags upstream refs/heads/main:refs/remotes/upstream/main
    $before = Invoke-SourceGit rev-parse HEAD
    $incoming = Invoke-SourceGit rev-parse upstream/main
    if ((Invoke-SourceGit merge-base $before origin/main) -ne (Invoke-SourceGit rev-parse origin/main)) {
        throw 'The fork has newer commits. Integrate origin/main locally first.'
    }
    if ((Invoke-SourceGit merge-base $before $incoming) -eq $incoming) {
        Write-Host 'The fork already contains upstream/main.'
        return
    }

    # Git computes the merge in its object database without touching the working tree.
    $preview = @(& git merge-tree --write-tree --name-only $before $incoming)
    if ($LASTEXITCODE -ne 0) {
        $preview | Select-Object -Skip 1 | Out-Host
        throw 'Automatic merge stopped. Resolve the overlap manually with git merge --no-ff upstream/main.'
    }
    Write-Host "Incoming commits: $(Invoke-SourceGit rev-list --count "$before..$incoming")"
    Invoke-SourceGit diff --shortstat $before $preview[0]
    if ($CheckOnly) { return }

    Invoke-SourceGit merge --no-ff --no-edit -m "Merge HuhDept/WinRust at $($incoming.Substring(0, 12))" $incoming
    Invoke-SourceGit merge-base --is-ancestor $before HEAD
    Invoke-SourceGit merge-base --is-ancestor $incoming HEAD
    Write-Host 'Merged locally. Review the diff, run tests and build before git push origin main.'
} finally {
    Pop-Location
}
