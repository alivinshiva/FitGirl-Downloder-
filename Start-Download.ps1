#Requires -Version 7.0
<#
.SYNOPSIS
    Easy entry point for the Downloader module: paste links into links.txt and run this script.

.DESCRIPTION
    Reads links from links.txt (next to this script by default), downloads them into the
    downloads folder and shows live progress. On first run, if links.txt does not exist yet,
    it is created from links.example.txt so you can paste your links into it.

.PARAMETER LinksFile
    Text file with one download link per line. Default: links.txt next to this script.

.PARAMETER Destination
    Folder to save files into. Default: downloads folder next to this script.

.PARAMETER Parallel
    Number of files downloaded at the same time. Default: 4.

.PARAMETER Retries
    Number of retries after a failed attempt. Default: 3.

.PARAMETER Overwrite
    Re-download files even if they already exist.

.PARAMETER NoStatusFile
    Do not write download-status.md.

.PARAMETER NoLog
    Do not write download.log.

.EXAMPLE
    pwsh ./Start-Download.ps1

.EXAMPLE
    pwsh ./Start-Download.ps1 -Destination D:\Downloads -Parallel 6
#>
[CmdletBinding()]
param(
    [string]$LinksFile,
    [string]$Destination,

    [ValidateRange(1, 64)]
    [int]$Parallel = 4,

    [ValidateRange(0, 50)]
    [int]$Retries = 3,

    [switch]$Overwrite,
    [switch]$NoStatusFile,
    [switch]$NoLog
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

if (-not $LinksFile) { $LinksFile = Join-Path $root 'links.txt' }
if (-not $Destination) { $Destination = Join-Path $root 'downloads' }

# First run: create links.txt from the example so the user has a file to paste links into.
if (-not (Test-Path -LiteralPath $LinksFile -PathType Leaf)) {
    $example = Join-Path $root 'links.example.txt'
    if (Test-Path -LiteralPath $example -PathType Leaf) {
        Copy-Item -LiteralPath $example -Destination $LinksFile
    } else {
        $template = @(
            '# Paste one download link per line (http or https).'
            '# Lines starting with # are ignored.'
            '# Optional custom filename: https://example.com/file.zip | my-name.zip'
        ) -join [Environment]::NewLine
        [System.IO.File]::WriteAllText($LinksFile, $template + [Environment]::NewLine)
    }
    Write-Host ''
    Write-Host "Created links file: $LinksFile"
    Write-Host 'Open it, paste your download link(s) (one per line), save, and run this script again.'
    Write-Host ''
    exit 0
}

# Friendly check: links file exists but has no URL yet.
$hasUrl = $false
foreach ($line in Get-Content -LiteralPath $LinksFile) {
    $t = ([string]$line).Trim()
    if ($t -and -not $t.StartsWith('#') -and $t -match 'https?://') { $hasUrl = $true; break }
}
if (-not $hasUrl) {
    Write-Host ''
    Write-Host "No links found in $LinksFile"
    Write-Host 'Open it, paste your download link(s) (one per line), save, and run this script again.'
    Write-Host ''
    exit 0
}

Import-Module (Join-Path $root 'Downloader\Downloader.psd1') -Force

$result = Start-BulkDownload -LinksFile $LinksFile -Destination $Destination -Parallel $Parallel -Retries $Retries `
    -Overwrite:$Overwrite -NoStatusFile:$NoStatusFile -NoLog:$NoLog -PassThru

if ($result -and $result.Failed -gt 0) { exit 1 }
exit 0
