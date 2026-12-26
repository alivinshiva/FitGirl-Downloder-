#Requires -Version 7.0
Set-StrictMode -Version Latest

$script:DefaultUserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'
$script:LogFilePath = $null
$script:UiLive = $false
$script:UiLastLength = 0

#region ---------------------------------------------------------------- UI helpers

function Clear-UiLive {
    if ($script:UiLive -and $script:UiLastLength -gt 0) {
        Write-Host ("`r" + (' ' * $script:UiLastLength) + "`r") -NoNewline
        $script:UiLastLength = 0
    }
}

function Show-UiLive {
    param([string]$Text)
    if (-not $script:UiLive) { return }
    $width = 0
    try { $width = [Console]::WindowWidth } catch { }
    if ($width -gt 20 -and $Text.Length -ge $width) { $Text = $Text.Substring(0, $width - 1) }
    $pad = [Math]::Max(0, $script:UiLastLength - $Text.Length)
    Write-Host ("`r" + $Text + (' ' * $pad)) -NoNewline
    $script:UiLastLength = $Text.Length
}

function Write-LogLine {
    param([string]$Message)
    if (-not $script:LogFilePath) { return }
    try {
        $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
        [System.IO.File]::AppendAllText($script:LogFilePath, $line + [Environment]::NewLine)
    } catch { }
}

function Write-Event {
    param([string]$Message)
    Clear-UiLive
    $prefix = "[{0}] " -f (Get-Date -Format 'HH:mm:ss')
    Write-Host ($prefix + $Message)
    Write-LogLine $Message
}

function Get-ProgressBar {
    param([double]$Percent, [int]$Width = 30)
    $n = [int][Math]::Round($Percent / 100 * $Width)
    if ($n -lt 0) { $n = 0 }
    if ($n -gt $Width) { $n = $Width }
    return ('#' * $n) + ('-' * ($Width - $n))
}

function Format-Bytes {
    param([object]$Bytes, [int]$Decimals = 2)
    if ($null -eq $Bytes) { return '?' }
    $b = [double]$Bytes
    if ($b -ge 1TB) { return ("{0:N$Decimals} TB" -f ($b / 1TB)) }
    if ($b -ge 1GB) { return ("{0:N$Decimals} GB" -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ("{0:N1} MB" -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ("{0:N1} KB" -f ($b / 1KB)) }
    return ("{0:N0} B" -f $b)
}

function Format-Duration {
    param([object]$Span)
    if ($null -eq $Span) { return 'n/a' }
    $s = [TimeSpan]$Span
    if ($s.TotalHours -ge 1) {
        return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($s.TotalHours), $s.Minutes, $s.Seconds)
    }
    return ('{0}:{1:00}' -f $s.Minutes, $s.Seconds)
}

function ConvertTo-MarkdownCell {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return (($Text -replace '\r?\n', ' ') -replace '\|', '\|')
}

#endregion

#region ------------------------------------------------------------- File helpers

function Get-CurlExecutable {
    $cmd = Get-Command -Name 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) {
        $cmd = Get-Command -Name 'curl' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (-not $cmd) {
        throw "curl was not found on PATH. Install curl and try again (Windows 10/11, macOS and most Linux distributions include it)."
    }
    return $cmd.Source
}

function ConvertTo-SafeFileName {
    param([string]$Name, [int]$MaxLength = 180)

    if ([string]::IsNullOrWhiteSpace($Name)) { return $null }
    $n = $Name.Trim()
    $n = $n -replace '\\', '/'
    $idx = $n.LastIndexOf('/')
    if ($idx -ge 0) { $n = $n.Substring($idx + 1) }
    $n = [regex]::Replace($n, '[<>:"/\\|?*\x00-\x1F]', '_')
    $n = $n.Trim()
    $n = $n.TrimEnd([char[]]@('.', ' '))
    if (-not $n -or $n -eq '.' -or $n -eq '..') { return $null }
    if ($IsWindows -and $n -match '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$') {
        $n = "_$n"
    }
    if ($n.Length -gt $MaxLength) {
        $ext = [System.IO.Path]::GetExtension($n)
        if ($ext.Length -gt 20) { $ext = '' }
        $base = [System.IO.Path]::GetFileNameWithoutExtension($n)
        $baseMax = [Math]::Max(1, $MaxLength - $ext.Length)
        if ($base.Length -gt $baseMax) { $base = $base.Substring(0, $baseMax) }
        $n = $base + $ext
    }
    return $n
}

function Get-FileNameFromContentDisposition {
    param([string]$Header)
    if ([string]::IsNullOrWhiteSpace($Header)) { return $null }

    $m = [regex]::Match($Header, "(?i)filename\*\s*=\s*(?:""([^""]*)""|([^;\s]+))")
    if ($m.Success) {
        $raw = if ($m.Groups[1].Success -and $m.Groups[1].Value) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        $raw = $raw -replace "^[^']*'[^']*'", ''
        try { $decoded = [Uri]::UnescapeDataString($raw) } catch { $decoded = $raw }
        $safe = ConvertTo-SafeFileName -Name $decoded
        if ($safe) { return $safe }
    }

    $m = [regex]::Match($Header, '(?i)filename\s*=\s*(?:"((?:\\.|[^"])*)"|([^;\s]+))')
    if ($m.Success) {
        $raw = if ($m.Groups[1].Success -and $m.Groups[1].Value) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        $raw = $raw -replace '\\(.)', '$1'
        $safe = ConvertTo-SafeFileName -Name $raw
        if ($safe) { return $safe }
    }
    return $null
}

function Get-FileNameFromUrl {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }
    try {
        $u = [Uri]$Url
        $p = [Uri]::UnescapeDataString($u.AbsolutePath)
        $p = $p.TrimEnd('/')
        if ($p -and $p.Contains('/')) {
            $seg = $p.Substring($p.LastIndexOf('/') + 1)
            return ConvertTo-SafeFileName -Name $seg
        }
    } catch { }
    return $null
}

function Get-FileLengthOnDisk {
    param([string]$Path)
    try {
        if (-not [System.IO.File]::Exists($Path)) { return $null }
        return [int64]([System.IO.FileInfo]::new($Path).Length)
    } catch {
        return $null
    }
}

function Get-FileLengthLive {
    param([string]$Path)
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try { return [int64]$fs.Length } finally { $fs.Dispose() }
    } catch {
        return $null
    }
}

function Get-FreeSpaceBytes {
    param([string]$Path)
    try {
        $root = [System.IO.Path]::GetPathRoot($Path)
        if (-not $root) { return $null }
        $di = [System.IO.DriveInfo]::new($root)
        return [int64]$di.AvailableFreeSpace
    } catch {
        return $null
    }
}

#endregion

#region ------------------------------------------------------------- Link parsing

function Read-DownloadLinkFile {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Links file not found: $Path"
    }

    $entries = [System.Collections.Generic.List[object]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $lineNo = 0

    foreach ($raw in Get-Content -LiteralPath $Path) {
        $lineNo++
        $line = ([string]$raw).Trim()
        if (-not $line) { continue }
        if ($line.StartsWith('#')) { continue }
        $line = [regex]::Replace($line, '\s+#.*$', '').Trim()
        if (-not $line) { continue }

        $parts = $line -split '\|', 2
        $url = $parts[0].Trim().Trim('"').Trim("'")
        $name = if ($parts.Count -gt 1) { $parts[1].Trim().Trim('"').Trim("'") } else { $null }

        if ($url -notmatch '^https?://') {
            Write-Warning "Line ${lineNo}: not an http/https URL, skipped: $url"
            continue
        }

        if ($name) {
            $safe = ConvertTo-SafeFileName -Name $name
            if (-not $safe) {
                Write-Warning "Line ${lineNo}: invalid custom filename '$name', ignored."
                $name = $null
            } else {
                $name = $safe
            }
        }

        $key = $url + '|' + ($name ?? '')
        if (-not $seen.Add($key)) {
            Write-Warning "Line ${lineNo}: duplicate link, skipped: $url"
            continue
        }

        $entries.Add([pscustomobject]@{
            Index        = $entries.Count + 1
            Line         = $lineNo
            Url          = $url
            ExplicitName = $name
        })
    }

    foreach ($e in $entries) { $e }
}

#endregion

#region --------------------------------------------------------- Metadata resolver

function Resolve-LinkMetadata {
    param(
        [object[]]$Entries,
        [int]$Parallel = 4,
        [string]$UserAgent,
        [int]$TimeoutSeconds = 30
    )

    $resolveBlock = {
        param([string]$Url, [string]$UserAgent, [int]$TimeoutSeconds)

        $res = [ordered]@{
            FinalUrl           = $Url
            ContentDisposition = $null
            Size               = $null
            HttpStatus         = $null
            Error              = $null
        }
        $client = $null
        $cts = $null
        try {
            $handler = [System.Net.Http.HttpClientHandler]::new()
            $handler.AllowAutoRedirect = $true
            $handler.MaxAutomaticRedirections = 10
            $client = [System.Net.Http.HttpClient]::new($handler)
            $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan

            $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $Url)
            [void]$req.Headers.TryAddWithoutValidation('User-Agent', $UserAgent)
            [void]$req.Headers.TryAddWithoutValidation('Accept', '*/*')
            [void]$req.Headers.TryAddWithoutValidation('Accept-Encoding', 'identity')
            [void]$req.Headers.TryAddWithoutValidation('Range', 'bytes=0-0')

            $cts = [System.Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds($TimeoutSeconds))
            $resp = $client.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead, $cts.Token).GetAwaiter().GetResult()
            try {
                $res.HttpStatus = [int]$resp.StatusCode
                if ($resp.RequestMessage -and $resp.RequestMessage.RequestUri) {
                    $res.FinalUrl = $resp.RequestMessage.RequestUri.AbsoluteUri
                }

                $cdVals = $null
                if ($resp.Content.Headers.TryGetValues('Content-Disposition', [ref]$cdVals)) {
                    $res.ContentDisposition = [string](@($cdVals)[0])
                }

                $cr = $resp.Content.Headers.ContentRange
                if ($res.HttpStatus -eq 206) {
                    # For a partial response, Content-Length is only the probe range (1 byte);
                    # the full file size is in Content-Range's "/total" part.
                    if ($null -ne $cr -and $null -ne $cr.Length) {
                        $res.Size = [int64]$cr.Length
                    }
                } elseif ($null -ne $resp.Content.Headers.ContentLength) {
                    $res.Size = [int64]$resp.Content.Headers.ContentLength
                }

                if ($res.HttpStatus -ge 400) {
                    $reason = $resp.ReasonPhrase
                    if (-not $reason) { $reason = 'Error' }
                    $res.Error = "HTTP $($res.HttpStatus) $reason"
                }
            } finally {
                $resp.Dispose()
            }
        } catch {
            $ex = $_.Exception
            if ($ex -is [System.OperationCanceledException]) {
                $res.Error = "Timed out after ${TimeoutSeconds}s"
            } elseif ($ex.InnerException) {
                $res.Error = $ex.InnerException.Message
            } else {
                $res.Error = $ex.Message
            }
        } finally {
            if ($cts) { $cts.Dispose() }
            if ($client) { $client.Dispose() }
        }
        return ($res | ConvertTo-Json -Compress)
    }

    $queue = [System.Collections.Generic.Queue[object]]::new()
    foreach ($e in $Entries) { $queue.Enqueue($e) }
    $active = @{}
    $results = @{}
    $limit = [Math]::Max(1, [Math]::Min($Parallel, 8))

    while ($queue.Count -gt 0 -or $active.Count -gt 0) {
        while ($active.Count -lt $limit -and $queue.Count -gt 0) {
            $e = $queue.Dequeue()
            $job = Start-ThreadJob -ScriptBlock $resolveBlock -ArgumentList $e.Url, $UserAgent, $TimeoutSeconds -Name ("resolve-{0}" -f $e.Index)
            $active[$job.Id] = [pscustomobject]@{ Job = $job; Entry = $e }
        }
        Start-Sleep -Milliseconds 100
        foreach ($id in @($active.Keys)) {
            $a = $active[$id]
            if ($a.Job.State -in @('Completed', 'Failed', 'Stopped')) {
                $received = $null
                try { $received = Receive-Job -Job $a.Job -ErrorAction SilentlyContinue } catch { }
                $obj = $null
                if ($received) {
                    try { $obj = ($received | Select-Object -Last 1 | ConvertFrom-Json) } catch { }
                }
                if (-not $obj) {
                    $obj = [pscustomobject]@{
                        FinalUrl = $a.Entry.Url; ContentDisposition = $null; Size = $null; HttpStatus = $null; Error = 'Metadata probe failed'
                    }
                }
                $results[[int]$a.Entry.Index] = $obj
                Remove-Job -Job $a.Job -Force -ErrorAction SilentlyContinue
                $active.Remove($id)
            }
        }
    }

    return $results
}

#endregion

#region -------------------------------------------------- Progress snapshot & docs

function New-ProgressSnapshot {
    param(
        [object[]]$Items,
        [object[]]$TrackedItems,
        [datetime]$StartTime,
        [double]$SpeedBps,
        [string]$State,
        [string]$Destination,
        [string]$LinksFile,
        [string]$StatusPath,
        [bool]$StatusFileEnabled,
        [object]$FreeSpaceBytes
    )

    $now = Get-Date
    $totalKnown = [int64]0
    $downloaded = [int64]0
    $unknownSizes = 0
    foreach ($it in $TrackedItems) {
        if ($null -ne $it.Size) { $totalKnown += [int64]$it.Size } else { $unknownSizes++ }
        if ($null -ne $it.Bytes -and $it.Bytes -gt 0) { $downloaded += [int64]$it.Bytes }
    }
    $allKnown = ($unknownSizes -eq 0)

    $completed = @($Items | Where-Object { $_.Status -eq 'Completed' }).Count
    $skipped = @($Items | Where-Object { $_.Status -eq 'Skipped' }).Count
    $failed = @($Items | Where-Object { $_.Status -eq 'Failed' }).Count
    $active = @($Items | Where-Object { $_.Status -eq 'Downloading' }).Count
    $pending = @($Items | Where-Object { $_.Status -eq 'Pending' }).Count
    $retrying = @($Items | Where-Object { $_.Status -eq 'Retrying' }).Count
    $unfinished = $active + $pending + $retrying

    $elapsed = $now - $StartTime
    if ($elapsed.TotalSeconds -lt 0) { $elapsed = [TimeSpan]::Zero }

    $avgSpeed = if ($elapsed.TotalSeconds -gt 0) { $downloaded / $elapsed.TotalSeconds } else { 0 }
    $liveSpeed = if ($unfinished -gt 0) { [Math]::Max(0.0, $SpeedBps) } else { 0.0 }

    if ($allKnown -and $totalKnown -gt 0) {
        $pct = [Math]::Min(100.0, 100.0 * $downloaded / $totalKnown)
    } elseif ($allKnown -and $totalKnown -eq 0) {
        $pct = if ($failed -gt 0) { 0.0 } else { 100.0 }
    } elseif ($unfinished -eq 0) {
        if ($failed -eq 0) {
            $pct = 100.0
        } else {
            $den = [Math]::Max([double]$totalKnown, [double]$downloaded)
            $pct = if ($den -gt 0) { [Math]::Min(99.9, 100.0 * $downloaded / $den) } else { 0.0 }
        }
    } else {
        $pct = if ($totalKnown -gt 0) { [Math]::Min(99.9, 100.0 * $downloaded / $totalKnown) } else { 0.0 }
    }
    if ($pct -lt 0) { $pct = 0 }
    if ($pct -gt 100) { $pct = 100 }

    $eta = $null
    if ($unfinished -gt 0 -and $allKnown -and $liveSpeed -gt 0) {
        $remaining = [Math]::Max([double]0, [double]($totalKnown - $downloaded))
        $eta = [TimeSpan]::FromSeconds($remaining / $liveSpeed)
    }

    return [pscustomobject]@{
        GeneratedAt       = $now
        State             = $State
        Destination       = $Destination
        LinksFile         = $LinksFile
        StatusPath        = $StatusPath
        StatusFileEnabled = $StatusFileEnabled
        Items             = $Items
        TotalCount        = $Items.Count
        CompletedCount    = $completed
        SkippedCount      = $skipped
        FailedCount       = $failed
        ActiveCount       = $active
        PendingCount      = $pending
        RetryingCount     = $retrying
        UnfinishedCount   = $unfinished
        BytesDownloaded   = $downloaded
        TotalKnown        = $totalKnown
        AllSizesKnown     = $allKnown
        UnknownSizeCount  = $unknownSizes
        Pct               = [double]$pct
        SpeedBps          = [double]$liveSpeed
        AvgBps            = [double]$avgSpeed
        Elapsed           = $elapsed
        Eta               = $eta
        FreeSpaceBytes    = $FreeSpaceBytes
    }
}

function Format-LiveLine {
    param([object]$Snapshot)

    $bar = Get-ProgressBar -Percent $Snapshot.Pct -Width 20
    $totalTxt = Format-Bytes -Bytes $Snapshot.TotalKnown
    if (-not $Snapshot.AllSizesKnown) { $totalTxt = '>=' + $totalTxt }
    $done = $Snapshot.CompletedCount + $Snapshot.SkippedCount
    $etaTxt = if ($null -ne $Snapshot.Eta) { Format-Duration -Span $Snapshot.Eta } else { 'n/a' }
    $line = "[{0}] {1,5:N1}%  {2} / {3}  {4,5:N1} MB/s  ETA {5}  done {6}/{7}  active {8}" -f `
        $bar, $Snapshot.Pct, (Format-Bytes -Bytes $Snapshot.BytesDownloaded), $totalTxt, ($Snapshot.SpeedBps / 1MB), $etaTxt, $done, $Snapshot.TotalCount, $Snapshot.ActiveCount
    if ($Snapshot.FailedCount -gt 0) { $line += "  failed $($Snapshot.FailedCount)" }
    return $line
}

function Format-ItemStatus {
    param([object]$Item)
    switch ($Item.Status) {
        'Pending'     { return 'Pending' }
        'Downloading' {
            if ($null -ne $Item.Size -and $Item.Size -gt 0) {
                $p = [Math]::Min(100.0, 100.0 * $Item.Bytes / $Item.Size)
                return ('Downloading ({0:N1}%)' -f $p)
            }
            return 'Downloading'
        }
        'Retrying'    { return ('Retrying (next attempt {0}/{1})' -f ($Item.Attempts + 1), $Item.MaxAttempts) }
        'Completed'   { return 'Completed' }
        'Skipped'     { return 'Skipped (already exists)' }
        'Failed'      { return ('FAILED: ' + (ConvertTo-MarkdownCell -Text ([string]$Item.Error))) }
        default       { return [string]$Item.Status }
    }
}

function Write-StatusMarkdown {
    param([object]$Snapshot, [string]$Path)

    if (-not $Path) { return }
    $lines = [System.Collections.Generic.List[string]]::new()

    $lines.Add('# Bulk Download Status')
    $lines.Add('')
    $lines.Add(('- **State:** {0}' -f $Snapshot.State))
    $lines.Add(('- **Updated:** {0}' -f $Snapshot.GeneratedAt.ToString('yyyy-MM-dd HH:mm:ss')))
    $lines.Add('- **Destination:** `' + $Snapshot.Destination + '`')
    if ($Snapshot.LinksFile) { $lines.Add('- **Links file:** `' + $Snapshot.LinksFile + '`') }
    $lines.Add('')

    $totalTxt = Format-Bytes -Bytes $Snapshot.TotalKnown
    if (-not $Snapshot.AllSizesKnown) { $totalTxt = '>=' + $totalTxt }
    $bar = Get-ProgressBar -Percent $Snapshot.Pct -Width 30
    $lines.Add('```text')
    $lines.Add(("[{0}] {1,5:N1}%   {2} / {3}" -f $bar, $Snapshot.Pct, (Format-Bytes -Bytes $Snapshot.BytesDownloaded), $totalTxt))
    $lines.Add('```')
    $lines.Add('')

    $speedTxt = '{0:N1} MB/s / {1:N1} MB/s' -f ($Snapshot.SpeedBps / 1MB), ($Snapshot.AvgBps / 1MB)
    if ($Snapshot.State -eq 'DOWNLOADING') {
        $etaTxt = if ($null -ne $Snapshot.Eta) { Format-Duration -Span $Snapshot.Eta } else { 'n/a' }
    } else {
        $etaTxt = '-'
    }
    $filesTxt = 'completed {0}, failed {1}, skipped {2}, active {3}, pending {4}, retrying {5} (total {6})' -f `
        $Snapshot.CompletedCount, $Snapshot.FailedCount, $Snapshot.SkippedCount, $Snapshot.ActiveCount, $Snapshot.PendingCount, $Snapshot.RetryingCount, $Snapshot.TotalCount

    $lines.Add('| Metric | Value |')
    $lines.Add('|---|---|')
    $lines.Add(('- **Downloaded:** {0} of {1} ({2:N1}%)' -f (Format-Bytes -Bytes $Snapshot.BytesDownloaded), $totalTxt, $Snapshot.Pct))
    $lines.Add('- **Speed (now / avg):** ' + $speedTxt)
    $lines.Add('- **ETA:** ' + $etaTxt)
    $lines.Add('- **Elapsed:** ' + (Format-Duration -Span $Snapshot.Elapsed))
    $lines.Add('- **Files:** ' + $filesTxt)
    if ($null -ne $Snapshot.FreeSpaceBytes) {
        $lines.Add('- **Free space on destination:** ' + (Format-Bytes -Bytes $Snapshot.FreeSpaceBytes))
    }
    $lines.Add('')
    $lines.Add('## Files')
    $lines.Add('')
    $lines.Add('| # | File | Size | Downloaded | Status |')
    $lines.Add('|---:|---|---:|---:|---|')

    foreach ($it in $Snapshot.Items) {
        $sizeTxt = Format-Bytes -Bytes $it.Size
        $bytesTxt = if ($it.Bytes -gt 0) { Format-Bytes -Bytes $it.Bytes } else { '-' }
        $fileTxt = ConvertTo-MarkdownCell -Text ([string]$it.FileName)
        $statusTxt = ConvertTo-MarkdownCell -Text (Format-ItemStatus -Item $it)
        $lines.Add(("| {0} | {1} | {2} | {3} | {4} |" -f $it.Index, $fileTxt, $sizeTxt, $bytesTxt, $statusTxt))
    }
    $lines.Add('')
    $lines.Add('_This file is rewritten automatically while the download runs._')

    $tmp = "$Path.tmp"
    try {
        [System.IO.File]::WriteAllText($tmp, (($lines -join "`r`n") + "`r`n"), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
    } catch { }
}

#endregion

#region ------------------------------------------------------------ Main command

function Start-BulkDownload {
    <#
    .SYNOPSIS
        Downloads a list of HTTP(S) links in parallel with resume, retries and a live status file.

    .DESCRIPTION
        Reads one URL per line from a links text file and downloads each link into a destination folder.
        Uses curl for transfers, resumes partial files (.part), skips files that already exist, retries
        transient failures with exponential backoff, shows live console progress and continuously rewrites
        a Markdown status file (download-status.md) plus a plain-text log (download.log).

    .PARAMETER LinksFile
        Path to the text file containing links. One URL per line. Lines starting with # are ignored.
        A custom output filename can be supplied after a pipe: https://example.com/file.zip | my.zip

    .PARAMETER Destination
        Folder where downloaded files are saved. Created if it does not exist.

    .PARAMETER Parallel
        Maximum number of files downloaded at the same time. Default: 4.

    .PARAMETER Retries
        Number of retries after a failed attempt. Default: 3 (4 attempts total).

    .PARAMETER RetryDelaySeconds
        Base delay between retries in seconds; doubles after each failure (capped at 300s). Default: 5.

    .PARAMETER StatusIntervalSeconds
        How often download-status.md is rewritten. Default: 5.

    .PARAMETER Overwrite
        Re-download files even if they already exist in Destination (removes existing final and .part files).

    .PARAMETER NoStatusFile
        Do not create/update download-status.md.

    .PARAMETER NoLog
        Do not create/append download.log.

    .PARAMETER UserAgent
        User-Agent header sent with requests.

    .PARAMETER PassThru
        Return a summary object at the end.

    .EXAMPLE
        Start-BulkDownload -LinksFile .\links.txt -Destination D:\Downloads -Parallel 4

    .EXAMPLE
        $result = Start-BulkDownload -LinksFile .\links.txt -Destination .\downloads -PassThru
        if ($result.Failed -gt 0) { 'Some files failed' }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [Alias('Path', 'File')]
        [string]$LinksFile = (Join-Path (Get-Location).Path 'links.txt'),

        [Parameter(Position = 1)]
        [Alias('OutDir', 'OutputDirectory')]
        [string]$Destination = (Join-Path (Get-Location).Path 'downloads'),

        [ValidateRange(1, 64)]
        [int]$Parallel = 4,

        [ValidateRange(0, 50)]
        [int]$Retries = 3,

        [ValidateRange(1, 600)]
        [int]$RetryDelaySeconds = 5,

        [ValidateRange(1, 300)]
        [int]$StatusIntervalSeconds = 5,

        [switch]$Overwrite,
        [switch]$NoStatusFile,
        [switch]$NoLog,

        [string]$UserAgent = $script:DefaultUserAgent,

        [switch]$PassThru
    )

    if (-not (Test-Path -LiteralPath $LinksFile -PathType Leaf)) {
        throw "Links file not found: $LinksFile`nCreate it and paste one download link per line (see links.example.txt)."
    }
    $linksFilePath = (Resolve-Path -LiteralPath $LinksFile).ProviderPath

    $destFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    if (-not (Test-Path -LiteralPath $destFull -PathType Container)) {
        New-Item -ItemType Directory -Path $destFull -Force | Out-Null
    }

    $curlPath = Get-CurlExecutable

    $entries = @(Read-DownloadLinkFile -Path $linksFilePath)
    if ($entries.Count -eq 0) {
        throw "No download links found in $linksFilePath. Add one http/https URL per line and run again."
    }

    $statusPath = Join-Path $destFull 'download-status.md'
    $logPath = Join-Path $destFull 'download.log'
    $script:LogFilePath = if ($NoLog) { $null } else { $logPath }
    if ($script:LogFilePath) {
        Write-LogLine ('=' * 60)
        Write-LogLine ("Run started: {0} link(s) from {1} -> {2} (parallel={3}, retries={4}, overwrite={5})" -f $entries.Count, $linksFilePath, $destFull, $Parallel, $Retries, [bool]$Overwrite)
    }

    $isRedirected = $true
    try { $isRedirected = [Console]::IsOutputRedirected } catch { }
    $script:UiLive = (-not $isRedirected) -and ($Host.Name -eq 'ConsoleHost')
    $script:UiLastLength = 0

    Write-Host ('=' * 64)
    Write-Host 'Bulk Downloader'
    Write-Host ("  Links file : {0} ({1} link(s))" -f $linksFilePath, $entries.Count)
    Write-Host ("  Destination: {0}" -f $destFull)
    Write-Host ("  Parallel   : {0}   Retries: {1}   Engine: curl" -f $Parallel, $Retries)
    Write-Host ('=' * 64)

    # ---- Phase 1: resolve filenames / sizes ------------------------------------------------
    Write-Host ("Resolving {0} link(s)..." -f $entries.Count)
    $metaByIndex = Resolve-LinkMetadata -Entries $entries -Parallel $Parallel -UserAgent $UserAgent

    $items = [System.Collections.Generic.List[object]]::new()
    $probeNotes = [System.Collections.Generic.List[string]]::new()
    foreach ($e in $entries) {
        $meta = $metaByIndex[[int]$e.Index]
        $it = [pscustomobject]@{
            Index            = [int]$e.Index
            Line             = [int]$e.Line
            Url              = [string]$e.Url
            ExplicitName     = $e.ExplicitName
            UrlName          = $null
            HeaderName       = $null
            FinalUrl         = $null
            FileName         = $null
            Size             = $null
            Status           = 'Pending'
            Bytes            = [int64]0
            Error            = $null
            Attempts         = 0
            MaxAttempts      = $Retries + 1
            FirstStartedAt   = $null
            AttemptStartedAt = $null
            CompletedAt      = $null
            NextAttemptAt    = $null
            Process          = $null
            PartPath         = $null
            FinalPath        = $null
        }

        $urlName = Get-FileNameFromUrl -Url $e.Url
        $headerName = $null
        $finalUrl = $null
        if ($meta) {
            try { $finalUrl = [string]$meta.FinalUrl } catch { $finalUrl = $null }
            try {
                if ($meta.ContentDisposition) {
                    $headerName = Get-FileNameFromContentDisposition -Header ([string]$meta.ContentDisposition)
                }
            } catch { $headerName = $null }

            if ($meta.Error) {
                $probeNotes.Add(("Metadata unavailable for link {0} ({1}); will try downloading anyway (size unknown)." -f $e.Index, [string]$meta.Error))
            } elseif ($null -ne $meta.Size) {
                try {
                    $sz = [int64]$meta.Size
                    if ($sz -ge 0) { $it.Size = $sz }
                } catch { $it.Size = $null }
            }
        } else {
            $probeNotes.Add(("Metadata unavailable for link {0}; will try downloading anyway (size unknown)." -f $e.Index))
        }

        $it.UrlName = $urlName
        $it.HeaderName = $headerName
        $it.FinalUrl = $finalUrl

        $candidate = $null
        if ($e.ExplicitName) { $candidate = ConvertTo-SafeFileName -Name $e.ExplicitName }
        if (-not $candidate -and $headerName) { $candidate = $headerName }
        if (-not $candidate -and $urlName) { $candidate = $urlName }
        if (-not $candidate -and $finalUrl) { $candidate = Get-FileNameFromUrl -Url $finalUrl }
        if (-not $candidate) { $candidate = "download-{0:d2}.bin" -f $e.Index }
        $it.FileName = $candidate

        $items.Add($it)
    }

    # ---- unique filenames + final paths ----------------------------------------------------
    $usedNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($it in $items) {
        $name = [string]$it.FileName
        if ($usedNames.Contains($name)) {
            $ext = [System.IO.Path]::GetExtension($name)
            $base = [System.IO.Path]::GetFileNameWithoutExtension($name)
            if (-not $base) { $base = $name; $ext = '' }
            $k = 2
            do {
                $name = "{0} ({1}){2}" -f $base, $k, $ext
                $k++
            } while ($usedNames.Contains($name))
            $it.FileName = $name
        }
        [void]$usedNames.Add($name)
        $it.FinalPath = Join-Path $destFull $name
        $it.PartPath = $it.FinalPath + '.part'
    }

    $itemsArray = [object[]]$items.ToArray()

    # ---- initial states: skip existing, resume .part, finalize complete .part --------------
    foreach ($it in $itemsArray) {
        $finalExists = Test-Path -LiteralPath $it.FinalPath -PathType Leaf
        $partLen = Get-FileLengthOnDisk -Path $it.PartPath
        if ($null -eq $partLen) { $partLen = [int64]0 }

        if ($Overwrite) {
            if ($finalExists) {
                Remove-Item -LiteralPath $it.FinalPath -Force -ErrorAction SilentlyContinue
                $finalExists = $false
            }
            if ($partLen -gt 0) {
                Remove-Item -LiteralPath $it.PartPath -Force -ErrorAction SilentlyContinue
            }
            $partLen = [int64]0
        }

        if ($finalExists) {
            $it.Status = 'Skipped'
            $it.Error = $null
            $len = Get-FileLengthOnDisk -Path $it.FinalPath
            $it.Bytes = if ($null -ne $len) { [int64]$len } else { [int64]0 }
            continue
        }

        if ($null -ne $it.Size) {
            if ($partLen -gt 0 -and $partLen -eq $it.Size) {
                try {
                    Move-Item -LiteralPath $it.PartPath -Destination $it.FinalPath -Force -ErrorAction Stop
                    $it.Status = 'Completed'
                    $it.Bytes = [int64]$partLen
                    $it.CompletedAt = Get-Date
                    continue
                } catch {
                    # if finalize fails, leave as Pending and let curl retry
                }
            } elseif ($partLen -gt $it.Size) {
                Remove-Item -LiteralPath $it.PartPath -Force -ErrorAction SilentlyContinue
                $partLen = [int64]0
            }
        }
        $it.Bytes = if ($partLen -gt 0) { [int64]$partLen } else { [int64]0 }
    }

    # ---- report metadata probe notes / skips / pre-completed -------------------------------
    foreach ($note in $probeNotes) { Write-Event ("Note: " + $note) }
    foreach ($it in $itemsArray) {
        if ($it.Status -eq 'Skipped') {
            Write-Event ("Skipped (already exists): {0}" -f $it.FileName)
        } elseif ($it.Status -eq 'Completed') {
            Write-Event ("Already complete (partial found): {0}" -f $it.FileName)
        }
    }

    # ---- free space check ------------------------------------------------------------------
    $needBytes = [int64]0
    $unknownPending = 0
    foreach ($it in $itemsArray) {
        if ($it.Status -in @('Pending', 'Retrying')) {
            if ($null -ne $it.Size) {
                $rem = [int64]$it.Size - [int64]$it.Bytes
                if ($rem -gt 0) { $needBytes += $rem }
            } else {
                $unknownPending++
            }
        }
    }
    $freeBytes = Get-FreeSpaceBytes -Path $destFull
    if ($null -ne $freeBytes -and $needBytes -gt [int64]$freeBytes) {
        throw ("Not enough free space in {0}: need {1} for the remaining downloads, only {2} available." -f $destFull, (Format-Bytes -Bytes $needBytes), (Format-Bytes -Bytes $freeBytes))
    }
    if ($unknownPending -gt 0) {
        Write-Host ("Note: size unknown for {0} file(s); free-space check covers known sizes only." -f $unknownPending)
    }

    $trackedItems = @($itemsArray | Where-Object { $_.Status -ne 'Skipped' })

    $planKnown = [int64]0
    $planUnknown = 0
    $planPending = 0
    foreach ($it in $trackedItems) {
        if ($it.Status -in @('Pending', 'Retrying', 'Completed')) {
            if ($null -ne $it.Size) { $planKnown += [int64]$it.Size } else { $planUnknown++ }
            if ($it.Status -ne 'Completed') { $planPending++ }
        }
    }
    $planMsg = "To download: {0} file(s), {1}{2} (skipped {3}, already complete {4})" -f `
        $planPending, $(if ($planUnknown -gt 0) { '>=' } else { '' }), (Format-Bytes -Bytes $planKnown), `
        @($itemsArray | Where-Object { $_.Status -eq 'Skipped' }).Count, `
        @($itemsArray | Where-Object { $_.Status -eq 'Completed' }).Count
    Write-Event $planMsg

    # ---- Phase 2: download loop ------------------------------------------------------------
    $startTime = Get-Date
    $lastSampleTime = $startTime
    $lastSampleBytes = [int64]0
    $emaSpeed = 0.0
    $firstUi = $true
    $lastUiUpdate = [datetime]::MinValue
    $lastStatusWrite = [datetime]::MinValue
    $lastNonLivePrint = [datetime]::MinValue
    $loopCompleted = $false
    $loopError = $null
    $finalSnap = $null
    $fatalExitCodes = @(1, 2, 3, 23, 26, 27, 43, 48, 60, 67, 77, 78, 83)

    try {
        while ($true) {
            $now = Get-Date

            # 1) start eligible downloads
            $activeSlots = @($trackedItems | Where-Object { $_.Status -eq 'Downloading' }).Count
            foreach ($it in $trackedItems) {
                if ($activeSlots -ge $Parallel) { break }
                if ($it.Status -notin @('Pending', 'Retrying')) { continue }
                if ($null -ne $it.NextAttemptAt -and $it.NextAttemptAt -gt $now) { continue }

                try {
                    $psi = [System.Diagnostics.ProcessStartInfo]::new()
                    $psi.FileName = $curlPath
                    foreach ($a in @('-sS', '-L', '--fail', '--globoff', '--connect-timeout', '30', '--speed-limit', '1024', '--speed-time', '60', '-A', $UserAgent, '-o', $it.PartPath)) {
                        $psi.ArgumentList.Add($a)
                    }
                    $partLen = Get-FileLengthOnDisk -Path $it.PartPath
                    if ($null -eq $partLen) { $partLen = [int64]0 }
                    if ($partLen -gt 0) {
                        $psi.ArgumentList.Add('-C')
                        $psi.ArgumentList.Add('-')
                    }
                    $psi.ArgumentList.Add($it.Url)
                    $psi.UseShellExecute = $false
                    $psi.RedirectStandardError = $true
                    $psi.RedirectStandardOutput = $true
                    $psi.CreateNoWindow = $true

                    $p = [System.Diagnostics.Process]::Start($psi)
                    $it.Process = $p
                    $it.Status = 'Downloading'
                    $it.Attempts = [int]$it.Attempts + 1
                    $it.AttemptStartedAt = Get-Date
                    if ($null -eq $it.FirstStartedAt) { $it.FirstStartedAt = $it.AttemptStartedAt }
                    $it.NextAttemptAt = $null
                    $it.Error = $null
                    $it.Bytes = if ($partLen -gt 0) { [int64]$partLen } else { [int64]0 }
                    $activeSlots++

                    if ($it.Attempts -eq 1) {
                        $sizeTxt = if ($null -ne $it.Size) { Format-Bytes -Bytes $it.Size } else { 'size unknown' }
                        Write-Event ("[{0}/{1}] Starting {2} ({3})" -f $it.Index, $itemsArray.Count, $it.FileName, $sizeTxt)
                    } else {
                        Write-Event ("[{0}] Retrying {1} (attempt {2}/{3})" -f $it.Index, $it.FileName, $it.Attempts, $it.MaxAttempts)
                    }
                } catch {
                    $it.Error = "Could not start curl: $($_.Exception.Message)"
                    $it.Attempts = [int]$it.Attempts + 1
                    if ($null -eq $it.FirstStartedAt) { $it.FirstStartedAt = Get-Date }
                    if ($it.Attempts -ge $it.MaxAttempts) {
                        $it.Status = 'Failed'
                        Write-Event ("[{0}] FAILED {1}: {2}" -f $it.Index, $it.FileName, $it.Error)
                    } else {
                        $wait = [int][Math]::Min(300, [Math]::Max(1, $RetryDelaySeconds * [Math]::Pow(2, [Math]::Max(0, $it.Attempts - 1))))
                        $it.Status = 'Retrying'
                        $it.NextAttemptAt = (Get-Date).AddSeconds($wait)
                        Write-Event ("[{0}] Retry {1} in {2}s (attempt {3}/{4}): {5}" -f $it.Index, $it.FileName, $wait, ($it.Attempts + 1), $it.MaxAttempts, $it.Error)
                    }
                }
            }

            # 2) poll active downloads
            foreach ($it in $trackedItems) {
                if ($it.Status -ne 'Downloading' -or $null -eq $it.Process) { continue }

                $liveLen = Get-FileLengthLive -Path $it.PartPath
                if ($null -ne $liveLen) { $it.Bytes = [int64]$liveLen }

                $p = $it.Process
                $exited = $false
                try { $exited = $p.HasExited } catch { $exited = $true }
                if (-not $exited) { continue }

                $exitCode = -1
                $stderr = ''
                $stdout = ''
                try {
                    $exitCode = [int]$p.ExitCode
                    try { $stderr = [string]$p.StandardError.ReadToEnd() } catch { }
                    try { $stdout = [string]$p.StandardOutput.ReadToEnd() } catch { }
                } catch { }
                try { $p.Dispose() } catch { }
                $it.Process = $null

                $finalLen = Get-FileLengthOnDisk -Path $it.PartPath
                if ($null -eq $finalLen) { $finalLen = [int64]0 }
                $it.Bytes = [int64]$finalLen

                $errText = (@($stderr -split "\r?\n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
                if ($errText) { $errText = ([string]$errText -replace '^curl:\s*', '').Trim() }
                if (-not $errText) { $errText = "curl exit code $exitCode" }

                $isComplete = $false
                $nonRetryable = $false
                $immediateRetry = $false

                if ($exitCode -eq 0) {
                    $ok = $true
                    if ($finalLen -le 0 -and ($null -eq $it.Size -or $it.Size -gt 0)) {
                        $ok = $false
                        $errText = 'Downloaded file is empty'
                    } elseif ($null -ne $it.Size -and $it.Size -gt 0 -and $finalLen -lt $it.Size) {
                        $ok = $false
                        $errText = "Incomplete file: got $finalLen of $($it.Size) bytes"
                    }

                    if ($ok) {
                        try {
                            Move-Item -LiteralPath $it.PartPath -Destination $it.FinalPath -Force -ErrorAction Stop
                            $isComplete = $true
                            $it.Status = 'Completed'
                            $it.CompletedAt = Get-Date
                            $it.Error = $null
                            $it.Bytes = [int64]$finalLen
                            $elapsedFile = if ($null -ne $it.FirstStartedAt) { $it.CompletedAt - $it.FirstStartedAt } else { [TimeSpan]::Zero }
                            Write-Event ("[{0}/{1}] Completed {2} ({3} in {4})" -f $it.Index, $itemsArray.Count, $it.FileName, (Format-Bytes -Bytes $finalLen), (Format-Duration -Span $elapsedFile))
                        } catch {
                            $errText = "Could not finalize file: $($_.Exception.Message)"
                        }
                    }
                } elseif ($exitCode -eq 33) {
                    if ($finalLen -gt 0) { Remove-Item -LiteralPath $it.PartPath -Force -ErrorAction SilentlyContinue }
                    $it.Bytes = [int64]0
                    $errText = 'Server did not support resuming; restarting from zero'
                    $immediateRetry = $true
                } elseif ($exitCode -eq 22) {
                    if ($errText -match 'returned error:\s*(\d{3})') {
                        $http = [int]$Matches[1]
                        if ($http -eq 416) {
                            if ($finalLen -gt 0) { Remove-Item -LiteralPath $it.PartPath -Force -ErrorAction SilentlyContinue }
                            $it.Bytes = [int64]0
                            $errText = 'Server rejected resume range (HTTP 416); restarting from zero'
                            $immediateRetry = $true
                        } elseif ($http -in @(408, 429) -or $http -ge 500) {
                            # transient HTTP status -> retry
                        } else {
                            $nonRetryable = $true
                        }
                    }
                } elseif ($exitCode -in $fatalExitCodes) {
                    $nonRetryable = $true
                }

                if (-not $isComplete) {
                    if ($nonRetryable -or $it.Attempts -ge $it.MaxAttempts) {
                        $it.Status = 'Failed'
                        $it.Error = $errText
                        if ($finalLen -le 0) { Remove-Item -LiteralPath $it.PartPath -Force -ErrorAction SilentlyContinue }
                        Write-Event ("[{0}] FAILED {1}: {2}" -f $it.Index, $it.FileName, $errText)
                    } else {
                        if ($immediateRetry) {
                            $wait = 1
                            $it.NextAttemptAt = (Get-Date).AddSeconds(1)
                        } else {
                            $wait = [int][Math]::Min(300, [Math]::Max(1, $RetryDelaySeconds * [Math]::Pow(2, [Math]::Max(0, $it.Attempts - 1))))
                            $it.NextAttemptAt = (Get-Date).AddSeconds($wait)
                        }
                        $it.Status = 'Retrying'
                        $it.Error = $errText
                        Write-Event ("[{0}] Retry {1} in {2}s (attempt {3}/{4}): {5}" -f $it.Index, $it.FileName, $wait, ($it.Attempts + 1), $it.MaxAttempts, $errText)
                    }
                }
            }

            # 3) speed sampling, UI, status file
            $tickNow = Get-Date
            $activeNow = @($trackedItems | Where-Object { $_.Status -eq 'Downloading' }).Count
            $curBytes = [int64]0
            foreach ($it in $trackedItems) {
                if ($null -ne $it.Bytes -and $it.Bytes -gt 0) { $curBytes += [int64]$it.Bytes }
            }
            $dtSample = ($tickNow - $lastSampleTime).TotalSeconds
            if ($dtSample -ge 0.75) {
                if ($activeNow -eq 0) {
                    $emaSpeed = 0.0
                } else {
                    $inst = [Math]::Max(0.0, ($curBytes - $lastSampleBytes) / $dtSample)
                    if ($emaSpeed -le 0) { $emaSpeed = $inst } else { $emaSpeed = 0.25 * $inst + 0.75 * $emaSpeed }
                }
                $lastSampleBytes = $curBytes
                $lastSampleTime = $tickNow
            }

            $unfinished = @($trackedItems | Where-Object { $_.Status -in @('Pending', 'Downloading', 'Retrying') }).Count
            $ended = ($unfinished -eq 0)
            $stateName = 'DOWNLOADING'
            if ($ended) {
                $failedNow = @($itemsArray | Where-Object { $_.Status -eq 'Failed' }).Count
                $stateName = if ($failedNow -gt 0) { 'FINISHED WITH ERRORS' } else { 'COMPLETED' }
            }

            $freeNow = Get-FreeSpaceBytes -Path $destFull
            $snap = New-ProgressSnapshot -Items $itemsArray -TrackedItems $trackedItems -StartTime $startTime -SpeedBps $emaSpeed `
                -State $stateName -Destination $destFull -LinksFile $linksFilePath -StatusPath $statusPath -StatusFileEnabled (-not $NoStatusFile) -FreeSpaceBytes $freeNow

            if ($ended) {
                if (-not $NoStatusFile) { Write-StatusMarkdown -Snapshot $snap -Path $statusPath }
                $finalSnap = $snap
                $loopCompleted = $true
                break
            }

            if ($script:UiLive) {
                if ($firstUi -or ($tickNow - $lastUiUpdate).TotalSeconds -ge 0.5) {
                    Show-UiLive -Text (Format-LiveLine -Snapshot $snap)
                    $lastUiUpdate = $tickNow
                    $firstUi = $false
                }
            } else {
                if ($firstUi -or ($tickNow - $lastNonLivePrint).TotalSeconds -ge 30) {
                    Write-Host ("[{0}] {1}" -f $tickNow.ToString('HH:mm:ss'), (Format-LiveLine -Snapshot $snap))
                    $lastNonLivePrint = $tickNow
                    $firstUi = $false
                }
            }

            if (-not $NoStatusFile -and ($lastStatusWrite -eq [datetime]::MinValue -or ($tickNow - $lastStatusWrite).TotalSeconds -ge $StatusIntervalSeconds)) {
                Write-StatusMarkdown -Snapshot $snap -Path $statusPath
                $lastStatusWrite = $tickNow
            }

            Start-Sleep -Milliseconds 200
        }
    } catch {
        $loopError = $_
        throw
    } finally {
        foreach ($it in $itemsArray) {
            if ($null -ne $it.Process) {
                try { if (-not $it.Process.HasExited) { $it.Process.Kill() } } catch { }
                try { $it.Process.Dispose() } catch { }
                $it.Process = $null
            }
        }
        if (-not $loopCompleted) {
            try {
                Clear-UiLive
                $interruptedState = if ($null -ne $loopError) { 'ERROR - see console output' } else { 'INTERRUPTED - rerun the same command to resume' }
                $freeInt = Get-FreeSpaceBytes -Path $destFull
                $intSnap = New-ProgressSnapshot -Items $itemsArray -TrackedItems $trackedItems -StartTime $startTime -SpeedBps 0 `
                    -State $interruptedState -Destination $destFull -LinksFile $linksFilePath -StatusPath $statusPath -StatusFileEnabled (-not $NoStatusFile) -FreeSpaceBytes $freeInt
                if (-not $NoStatusFile) { Write-StatusMarkdown -Snapshot $intSnap -Path $statusPath }
                if ($script:UiLive) { Write-Host '' }
                Write-Host 'Interrupted. Partial files were kept; rerun the same command to resume.'
                Write-LogLine 'Interrupted - partial files kept for resume.'
            } catch { }
        }
    }

    # ---- final summary ---------------------------------------------------------------------
    $endTime = Get-Date
    $totalElapsed = $endTime - $startTime
    $finalState = $finalSnap.State
    $failedItems = @($itemsArray | Where-Object { $_.Status -eq 'Failed' })

    Clear-UiLive
    if ($script:UiLive) { Write-Host '' }
    Write-Host ''
    $header = if ($finalSnap.FailedCount -gt 0) { 'Download finished with errors' } else { 'Download finished' }
    Write-Host ("{0} in {1} (avg {2:N1} MB/s)" -f $header, (Format-Duration -Span $totalElapsed), ($finalSnap.AvgBps / 1MB))
    Write-Host ("  Completed: {0}   Skipped: {1}   Failed: {2}   Total: {3}" -f $finalSnap.CompletedCount, $finalSnap.SkippedCount, $finalSnap.FailedCount, $itemsArray.Count)
    Write-Host ("  Downloaded: {0}" -f (Format-Bytes -Bytes $finalSnap.BytesDownloaded))
    if ($failedItems.Count -gt 0) {
        Write-Host 'Failed files:'
        foreach ($it in $failedItems) {
            Write-Host ("  - {0}: {1}" -f $it.FileName, $it.Error)
        }
    }
    if (-not $NoStatusFile) { Write-Host ("  Status file: {0}" -f $statusPath) }
    if (-not $NoLog) { Write-Host ("  Log file   : {0}" -f $logPath) }

    Write-LogLine ("Run finished: state={0}; completed={1}; skipped={2}; failed={3}; total={4}; downloaded={5}; elapsed={6}" -f `
        $finalState, $finalSnap.CompletedCount, $finalSnap.SkippedCount, $finalSnap.FailedCount, $itemsArray.Count, (Format-Bytes -Bytes $finalSnap.BytesDownloaded), (Format-Duration -Span $totalElapsed))
    foreach ($it in $failedItems) { Write-LogLine ("FAILED {0}: {1}" -f $it.FileName, $it.Error) }
    [void]$itemsArray

    if ($PassThru) {
        $summaryItems = foreach ($it in $itemsArray) {
            [pscustomobject]@{
                Index    = $it.Index
                Url      = $it.Url
                FileName = $it.FileName
                Size     = $it.Size
                Bytes    = $it.Bytes
                Status   = $it.Status
                Error    = $it.Error
                Attempts = $it.Attempts
                Path     = if ($it.Status -in @('Completed', 'Skipped')) { $it.FinalPath } else { $null }
            }
        }
        return [pscustomobject]@{
            Destination     = $destFull
            Completed       = $finalSnap.CompletedCount
            Skipped         = $finalSnap.SkippedCount
            Failed          = $finalSnap.FailedCount
            Total           = $itemsArray.Count
            BytesDownloaded = [int64]$finalSnap.BytesDownloaded
            Elapsed         = $totalElapsed
            State           = $finalState
            StatusFile      = if ($NoStatusFile) { $null } else { $statusPath }
            LogFile         = if ($NoLog) { $null } else { $logPath }
            Items           = @($summaryItems)
        }
    }
}

#endregion

Export-ModuleMember -Function Start-BulkDownload
