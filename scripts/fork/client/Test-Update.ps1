# Run in a clean PowerShell 7 process. These tests use no credentials or live installation.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Source.ps1"
. "$PSScriptRoot\Install.ps1"

function Assert-True([bool]$Value, [string]$Message) {
    if (!$Value) { throw $Message }
}
function Assert-Rejected([scriptblock]$Operation) {
    try { & $Operation } catch { return }
    throw 'Expected the update to be blocked.'
}

$installed = '1' * 40
$candidate = '2' * 40
$main = '3' * 40
$run = @{
    repository=@{full_name=$Repo}; head_repository=@{full_name=$Repo}; status='completed'
    path=$Workflow; event='schedule'; conclusion='success'; head_branch='main'; head_sha=$installed; run_number=25
}
$artifact = @{
    id=27; name="winrust-x64-$candidate"; digest=('sha256:' + 'f' * 64); size_in_bytes=65536
    workflow_run=@{id=47; head_branch='main'; head_sha=$installed}
}
$comparison = @{
    status='ahead'; total_commits=1; files=@(@{filename='plugins/topbar/src/main.rs'})
    commits=@(@{parents=@(@{sha=$installed}); commit=@{message='Update the editor'}})
}
$plan = @{name='plan'; conclusion='failure'; check_run_url='https://api.github.com/repos/Xopoko/WinRust/check-runs/51'}
$annotation = @{annotation_level='failure'; title='Upstream merge conflict'; message="$installed $candidate"}
function Get-GitHubData([string]$Endpoint) {
    switch ($Endpoint) {
        'branches/main' { @{commit=@{sha=$main}} }
        'actions/workflows/fork-update.yml/runs?branch=main&per_page=20' { @{workflow_runs=@($run)} }
        'actions/artifacts?per_page=100' { @{artifacts=@($artifact)} }
        'actions/runs/47' { $run }
        'actions/runs/47/jobs' { @{jobs=@($plan)} }
        'check-runs/51/annotations' { $annotation }
        "git/commits/$candidate" { @{parents=@(@{sha=$installed},@{sha='4'*40})} }
        "compare/$candidate...$main" { @{status=$ancestry} }
        "compare/$installed...$candidate" { $comparison }
        default { throw "Unexpected endpoint $Endpoint" }
    }
}

$ancestry = 'ahead'
Assert-True ((Find-Update $installed).Update.Sha -eq $candidate) 'Missing verified merge'
$ancestry = 'diverged'
Assert-True ($null -eq (Find-Update $installed).Update) 'Unpublished branch'
$ancestry = 'ahead'
$run.conclusion = 'failure'
Assert-True ($null -eq (Find-Update $installed).Update) 'Failed test suite'
Assert-True ((Get-MergeConflict 47 $installed).source -ceq $candidate) 'Conflict with exact parents'
Assert-True ($null -eq (Get-MergeConflict 47 $main)) 'Stale failure'
$annotation.title = 'Git fetch failed'
Assert-True ($null -eq (Get-MergeConflict 47 $installed)) 'Unrelated failure'
$annotation.title = 'Upstream merge conflict'
$plan.conclusion = 'success'
Assert-True ($null -eq (Get-MergeConflict 47 $installed)) 'Windows test failure'
$plan.conclusion = 'failure'
$run.event = 'pull_request'
Assert-True ($null -eq (Get-MergeConflict 47 $installed)) 'Untrusted run'
$run.conclusion = 'success'
$run.event = 'pull_request'
Assert-True ($null -eq (Find-Update $installed).Update) 'Pull request artifact'
$run.event = 'push'
$run.head_repository.full_name = 'other/repository'
Assert-True ($null -eq (Find-Update $installed).Update) 'Untrusted fork'
$run.head_repository.full_name = $Repo
$comparison.files = @(@{filename='scripts/fork/client/Source.ps1'},@{filename='docs/notes.md'})
Assert-True ($null -eq (Find-Update $installed).Update) 'Documentation or checker only'

function New-TestPackage([string[]]$Entries) {
    $id = [guid]::NewGuid().ToString('N')
    $archive = Join-Path $sandbox "$id.zip"
    $zip = [IO.Compression.ZipFile]::Open($archive,'Create')
    try {
        foreach ($leaf in $Entries) {
            $stream = $zip.CreateEntry($leaf).Open()
            try { $stream.Write([byte[]]::new(2048),0,2048) } finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    return @{ Archive=$archive; Info=@{ Bytes=(Get-Item $archive).Length; Digest=(Get-FileHash $archive).Hash }; Directory=$out }
}

$sandbox = [IO.Directory]::CreateTempSubdirectory('WinRustChecks').FullName
$out = [IO.Directory]::CreateDirectory((Join-Path $sandbox 'package')).FullName
try {
    $entries = @($Names | ForEach-Object { "$_.exe" })
    $p = New-TestPackage $entries
    $p.Info.Digest = '0' * 64
    Assert-Rejected { Expand-VerifiedBuild @p }
    $p = New-TestPackage ($entries + '../outside.exe')
    Assert-Rejected { Expand-VerifiedBuild @p }
    $p = New-TestPackage ($entries + $entries[0])
    Assert-Rejected { Expand-VerifiedBuild @p }
    $p = New-TestPackage $entries[1..8]
    Assert-Rejected { Expand-VerifiedBuild @p }
    Assert-True (!(Get-ChildItem $out)) 'Rejected files were extracted'
    $p = New-TestPackage $entries
    Expand-VerifiedBuild @p
    Assert-True ((Get-ChildItem $out).Count -eq $Names.Count) 'Missing extracted files'
    Write-Output 'Passed workflow, ancestry, change detection and package integrity checks.'
} finally {
    foreach ($leaf in $entries) { [IO.File]::Delete((Join-Path $out $leaf)) }
    [IO.Directory]::Delete($out)
    foreach ($file in [IO.Directory]::GetFiles($sandbox,'*.zip')) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($sandbox)
}
