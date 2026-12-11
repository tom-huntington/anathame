[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateRange(1, 25)]
    [int] $Day,

    [string] $Session = $env:AOC_SESSION
)

$ErrorActionPreference = 'Stop'
if (-not $PSBoundParameters.ContainsKey('Day')) {
    # Puzzles unlock at midnight US Eastern time.
    $eastern = [System.TimeZoneInfo]::FindSystemTimeZoneById('Eastern Standard Time')
    $now = [System.TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $eastern)
    if ($now.Month -ne 12 -or $now.Day -gt 25) {
        throw "No -Day given and today ($($now.ToString('yyyy-MM-dd')) US Eastern) is not an Advent of Code day."
    }
    $Day = $now.Day
}
$prefix = Join-Path $PSScriptRoot ('day{0:D2}' -f $Day)
$inputPath = Join-Path $PSScriptRoot "$Day.in"
$part1Path = "${prefix}_part1only.html"
$part2Path = "${prefix}.html"

foreach ($extension in 'an', 'ex') {
    $path = Join-Path $PSScriptRoot "$Day.$extension"
    if (-not (Test-Path -LiteralPath $path)) {
        New-Item -ItemType File -Path $path | Out-Null
        Write-Host "Created $path"
    }
}

if ((Test-Path -LiteralPath $inputPath) -and
    (Test-Path -LiteralPath $part1Path) -and
    (Test-Path -LiteralPath $part2Path)) {
    Write-Host "Day $Day is already cached."
    return
}

if (-not $Session) {
    $sessionPath = Join-Path $PSScriptRoot '.aoc-session'
    if (Test-Path -LiteralPath $sessionPath) {
        $Session = (Get-Content -LiteralPath $sessionPath -Raw).Trim()
    }
}
if (-not $Session) {
    throw 'Set AOC_SESSION, pass -Session, or put your session token in .aoc-session.'
}
$Session = $Session.Trim() -replace '^session=', ''
$url = "https://adventofcode.com/2026/day/$Day"
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Get-AocContent([string] $Uri) {
    $temporaryPath = [System.IO.Path]::GetTempFileName()
    try {
        & curl.exe --fail --silent --show-error --header "Cookie: session=$Session" --output $temporaryPath $Uri
        if ($LASTEXITCODE -ne 0) {
            throw "Download failed for $Uri (curl exit code $LASTEXITCODE)."
        }
        return [System.IO.File]::ReadAllText($temporaryPath)
    }
    finally {
        Remove-Item -LiteralPath $temporaryPath -ErrorAction SilentlyContinue
    }
}

if (-not (Test-Path -LiteralPath $inputPath)) {
    $content = Get-AocContent "$url/input"
    if ($content -match '(?is)^\s*<!doctype|^\s*<html' -or
        $content -match 'Please log in') {
        throw 'The server returned a login page instead of puzzle input.'
    }
    [System.IO.File]::WriteAllText($inputPath, $content, $utf8)
    Write-Host "Saved $inputPath"

    # Show the fresh input, truncating lines so they don't wrap.
    $width = 120
    try { if ([Console]::WindowWidth -gt 1) { $width = [Console]::WindowWidth } } catch {}
    $ellipsis = [char]0x2026
    foreach ($line in ($content.TrimEnd("`r", "`n") -split '\r?\n')) {
        if ($line.Length -ge $width) {
            $line = $line.Substring(0, $width - 2) + $ellipsis
        }
        Write-Host $line
    }
}

if (-not (Test-Path -LiteralPath $part1Path) -or
    -not (Test-Path -LiteralPath $part2Path)) {
    $html = Get-AocContent $url
    $articles = [regex]::Matches($html, '(?is)<article\b[^>]*>.*?</article\s*>')
    switch ($articles.Count) {
        1 {
            if (-not (Test-Path -LiteralPath $part1Path)) {
                [System.IO.File]::WriteAllText($part1Path, $html, $utf8)
                Write-Host "Saved $part1Path"
            }
            Write-Host 'Part 2 is not available yet; run again after unlocking it.'
        }
        2 {
            if (-not (Test-Path -LiteralPath $part1Path)) {
                # Preserve the page wrapper while retaining only the first article.
                $part1Html = $html.Remove($articles[1].Index, $articles[1].Length)
                [System.IO.File]::WriteAllText($part1Path, $part1Html, $utf8)
                Write-Host "Saved $part1Path"
            }
            if (-not (Test-Path -LiteralPath $part2Path)) {
                [System.IO.File]::WriteAllText($part2Path, $html, $utf8)
                Write-Host "Saved $part2Path"
            }
        }
        default { throw "Expected one or two article elements; received $($articles.Count). HTML was not cached." }
    }
}
