# Windows x64, PowerShell 7. The client never invokes code from the downloaded archive.
$Repo = 'Xopoko/WinRust'
$Workflow = '.github/workflows/fork-update.yml'
$Names = @('topbar','oxid-settings','rusty-lyrics','reshell','rust-explorer','rs-shell',
           'rust-settings','rs-wallpaper','view-bar-spotify')

function Invoke-QuietTool([string]$Path, [string[]]$Arguments, [string]$File, [int]$Timeout = 90000) {
    $psi = [Diagnostics.ProcessStartInfo]::new($Path)
    $psi.CreateNoWindow = $true
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Environment['GH_PROMPT_DISABLED'] = '1'
    $psi.Environment['GH_NO_UPDATE_NOTIFIER'] = '1'
    foreach ($arg in $Arguments) { $psi.ArgumentList.Add($arg) }
    $output = $null
    $process = [Diagnostics.Process]::Start($psi)
    try {
        $errorText = $process.StandardError.ReadToEndAsync()
        if ($File) {
            $output = [IO.File]::Open($File, 'CreateNew', 'Write', 'None')
            $copy = $process.StandardOutput.BaseStream.CopyToAsync($output)
        } else {
            $copy = $process.StandardOutput.ReadToEndAsync()
        }
        if (!$process.WaitForExit($Timeout)) { $process.Kill($true); throw 'Превышено время ожидания.' }
        $result = $copy.GetAwaiter().GetResult()
        if ($process.ExitCode) {
            $message = $errorText.GetAwaiter().GetResult().Split([char]10)[0]
            throw "$([IO.Path]::GetFileName($Path)) ($($process.ExitCode)) $message"
        }
        if (!$File) { return $result }
    } finally {
        if ($output) { $output.Dispose() }
        $process.Dispose()
    }
}

function Get-GitHubData([string]$Endpoint) {
    $raw = Invoke-QuietTool $Gh @('api','--hostname','github.com',"repos/$Repo/$Endpoint")
    $raw | ConvertFrom-Json -Depth 40
}

function Test-EligibleRun($Run) {
    return $Run.repository.full_name -eq $Repo -and $Run.head_repository.full_name -eq $Repo -and
        $Run.path -eq $Workflow -and $Run.head_branch -eq 'main' -and
        $Run.event -in 'push','schedule','workflow_dispatch' -and
        $Run.status -eq 'completed' -and $Run.conclusion -eq 'success'
}

function Get-MergeConflict([long]$RunId, [string]$Main) {
    if (!$RunId -or $Main -cnotmatch '^[a-f0-9]{40}$') { return }
    $run = Get-GitHubData "actions/runs/$RunId"
    if ($run.path -ne $Workflow -or $run.repository.full_name -ne $Repo -or
        $run.head_repository.full_name -ne $Repo -or $run.head_branch -ne 'main' -or
        $run.head_sha -cne $Main -or $run.status -ne 'completed' -or $run.conclusion -ne 'failure' -or
        $run.event -notin 'schedule','push','workflow_dispatch') { return }
    $plan = @((Get-GitHubData "actions/runs/$RunId/jobs").jobs |
        Where-Object { $_.name -eq 'plan' -and $_.conclusion -eq 'failure' })
    if ($plan.Count -ne 1 -or $plan[0].check_run_url -cnotmatch '/check-runs/([0-9]+)$') { return }
    $checkId = [long]$Matches[1]
    foreach ($note in (Get-GitHubData "check-runs/$checkId/annotations")) {
        if ($note.annotation_level -eq 'failure' -and $note.title -ceq 'Upstream merge conflict' -and
            $note.message -cmatch "^$Main ([0-9a-f]{40})$") {
            return @{ run=$RunId; base=$Main; source=$Matches[1] }
        }
    }
}

function Test-CodeChange($Comparison) {
    if ($Comparison.status -ne 'ahead') { return $false }
    # The compare endpoint caps the file list at 300.
    if (!$Comparison.files -or $Comparison.files.Count -ge 300) { return $true }
    return [bool]($Comparison.files | Where-Object {
        $_.filename -notmatch '^(\.github/|docs/|scripts/fork/|scripts/sync-upstream\.ps1$)|\.md$' -or
        ($_.previous_filename -and $_.previous_filename -notmatch '^(\.github/|docs/|scripts/fork/)|\.md$')
    } | Select-Object -First 1)
}

function Find-Update([string]$Installed) {
    if ($Installed -cnotmatch '^[a-f0-9]{40}$') { throw 'Неизвестна установленная версия.' }
    $main = (Get-GitHubData 'branches/main').commit.sha
    if ($main -cnotmatch '^[a-f0-9]{40}$') { throw 'Не удалось проверить ветку main.' }
    $runs = (Get-GitHubData 'actions/workflows/fork-update.yml/runs?branch=main&per_page=20').workflow_runs
    $last = $runs | Where-Object { $_.head_repository.full_name -eq $Repo } |
        Sort-Object created_at -Descending | Select-Object -First 1
    $status = [ordered]@{ Main=$main; Failure=0; Update=$null }
    if ($last.conclusion -in 'failure','timed_out','action_required') { $status.Failure = [long]$last.id }
    if ($Installed -eq $main) { return $status }
    $list = (Get-GitHubData 'actions/artifacts?per_page=100').artifacts
    foreach ($item in ($list | Sort-Object created_at -Descending)) {
        if ($item.expired -or $item.name -cnotmatch '^winrust-x64-([a-f0-9]{40})$') { continue }
        $sha = $Matches[1]
        if ($sha -eq $Installed) { break }
        $id = [long]$item.workflow_run.id
        if (!$id -or $item.workflow_run.head_branch -ne 'main') { continue }
        $run = Get-GitHubData "actions/runs/$id"
        if (!(Test-EligibleRun $run) -or $run.head_sha -ne $item.workflow_run.head_sha) { continue }
        if ($sha -ne $run.head_sha) {
            $commit = Get-GitHubData "git/commits/$sha"
            if ($commit.parents.Count -ne 2 -or $commit.parents[0].sha -ne $run.head_sha) { continue }
        }
        if ($sha -ne $main -and (Get-GitHubData "compare/$sha...$main" ).status -ne 'ahead') { continue }
        $diff = Get-GitHubData "compare/$Installed...$sha"
        if (!(Test-CodeChange $diff)) { break }
        if ($item.digest -cnotmatch '^sha256:[0-9a-f]{64}$' -or $item.size_in_bytes -gt 134217728) {
            throw 'Не удалось подтвердить размер или контрольную сумму архива.'
        }
        $messages = @($diff.commits | Where-Object { $_.parents.Count -eq 1 } |
            Select-Object -Last 3 | ForEach-Object { ($_.commit.message -split '\r?\n')[0] -replace '[\p{C}]','' })
        $status.Update = @{
            Sha=$sha; Artifact=[long]$item.id; Digest=$item.digest.Substring(7); Bytes=[long]$item.size_in_bytes
            Number=[long]$run.run_number; Run=$id; Messages=$messages; Count=[int]$diff.total_commits
        }
        break
    }
    return $status
}

function Expand-VerifiedBuild([string]$Archive, $Info, [string]$Directory) {
    if ((Get-Item -LiteralPath $Archive).Length -ne $Info.Bytes -or
        (Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne $Info.Digest) {
        throw 'Архив не совпадает с опубликованной сборкой.'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $allowed = @($Names | ForEach-Object { "$_.exe" })
        $total = 0L
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -cnotin $allowed -or $entry.Length -lt 1024 -or $entry.Length -gt 100MB) {
                throw 'Неожиданный файл в сборке.'
            }
            $allowed = @($allowed | Where-Object { $_ -cne $entry.FullName })
            $total += $entry.Length
            if ($total -gt 256MB) { throw 'Слишком большой объём файлов.' }
        }
        if ($allowed.Count) { throw 'В сборке отсутствуют компоненты.' }
        foreach ($entry in $zip.Entries) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $Directory $entry.Name), $false)
        }
    } finally { $zip.Dispose() }
}

function Get-VerifiedBuild($Info, [string]$Directory) {
    $zip = Join-Path $Directory 'package.zip'
    $id = [long]$Info.Artifact
    Invoke-QuietTool $Gh @('api','--hostname','github.com',"repos/$Repo/actions/artifacts/$id/zip") $zip 300000
    Expand-VerifiedBuild $zip $Info $Directory
    $hashes = [ordered]@{}
    foreach ($name in $Names) {
        $file = Join-Path $Directory "$name.exe"
        $hashes[$name] = (Get-FileHash -LiteralPath $file).Hash
    }
    $scanner = Get-ChildItem 'C:\ProgramData\Microsoft\Windows Defender\Platform\*\MpCmdRun.exe' |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (!$scanner -or (Get-AuthenticodeSignature $scanner.FullName).Status -ne 'Valid') {
        throw 'Не удалось проверить подпись Microsoft Defender.'
    }
    $report = Invoke-QuietTool $scanner.FullName @('-Scan','-ScanType','3','-File',$Directory) '' 300000
    if ($report -notmatch 'found no threats|угроз не обнаружено|угрозы не обнаружены') {
        throw 'Defender не подтвердил проверку сборки.'
    }
    foreach ($name in $Names) {
        if ((Get-FileHash -LiteralPath (Join-Path $Directory "$name.exe")).Hash -ne $hashes[$name]) {
            throw 'Файл изменился после проверки архива.'
        }
    }
    return $hashes
}
