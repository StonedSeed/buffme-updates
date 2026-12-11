# Copies one Buff Me zip into this folder and rebuilds the download page.
# It does not delete older zips. It does not post to Discord.
# A public upload needs a GitHub login. This script does not invent one.

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ZipPath,
    [switch]$Push
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# A missing GitHub release or remote is a normal check, not a crash.
$PSNativeCommandUseErrorActionPreference = $false

function Stop-Script {
    param([Parameter(Mandatory = $true)][string]$Message, [Parameter(Mandatory = $true)][int]$Code)
    [Console]::Error.WriteLine($Message)
    exit $Code
}

$root = $PSScriptRoot
$versions = Join-Path $root 'versions'
if (-not (Test-Path -LiteralPath $ZipPath -PathType Leaf)) {
    Stop-Script -Message "Zip not found: $ZipPath" -Code 1
}
$zipItem = Get-Item -LiteralPath $ZipPath
if ($zipItem.Extension -ne '.zip') {
    Stop-Script -Message 'Pass a .zip file.' -Code 1
}

New-Item -ItemType Directory -Path $versions -Force | Out-Null
$dest = Join-Path $versions $zipItem.Name
Copy-Item -LiteralPath $zipItem.FullName -Destination $dest -Force

function Get-PackVersion {
    param([string]$Zip)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $entry = $archive.Entries | Where-Object { $_.FullName.Replace('\', '/') -match '(^|/)BuffMe/BuffMe\.toc$' } | Select-Object -First 1
        if (-not $entry) { return $null }
        $reader = New-Object System.IO.StreamReader($entry.Open())
        try {
            $text = $reader.ReadToEnd()
        }
        finally {
            $reader.Close()
        }
        if ($text -match '(?m)^## Version:\s*(\S+)') { return $Matches[1] }
        return $null
    }
    finally {
        $archive.Dispose()
    }
}

$packs = @(Get-ChildItem -LiteralPath $versions -Filter '*.zip' -File | Sort-Object Name -Descending)
$rows = New-Object System.Collections.Generic.List[string]
foreach ($pack in $packs) {
    $version = Get-PackVersion -Zip $pack.FullName
    $label = $pack.Name
    if ($version) { $label = "Buff Me $version" }
    $sizeKb = [Math]::Round($pack.Length / 1KB, 1)
    $href = 'versions/' + [uri]::EscapeDataString($pack.Name)
    $rows.Add("<li><a href=""$href"">$label</a> ($sizeKb KB)</li>")
}
if ($rows.Count -eq 0) {
    Stop-Script -Message 'No zip was copied.' -Code 1
}

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Buff Me downloads</title>
</head>
<body>
<h1>Buff Me downloads</h1>
<p>Forever game. Paladins. The newest pack is first.</p>
<ul>
$($rows -join "`n")
</ul>
<p>Unzip the pack anywhere. Double-click Install Buff Me, or drag the zip onto Drop Buff Me here. Type Y. Then enable Buff Me at the character screen. If you are already in the game, type /reload.</p>
</body>
</html>
"@
Set-Content -LiteralPath (Join-Path $root 'index.html') -Value $html -Encoding utf8
Write-Output "Page: $(Join-Path $root 'index.html')"
Write-Output "Added: $($zipItem.Name)"

if (-not $Push) {
    Write-Output 'Local only. Discord was not contacted. GitHub was not contacted.'
    exit 0
}

function Resolve-Tool {
    param([string]$Name, [string]$Fallback)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.PSObject.Properties['Source'] -and $cmd.Source) { return [string]$cmd.Source }
    if ($Fallback -and (Test-Path -LiteralPath $Fallback)) { return (Resolve-Path -LiteralPath $Fallback).Path }
    return $null
}

$env:Path = 'C:\Program Files\GitHub CLI;C:\Users\ifrit\AppData\Local\grok\git\2.55.0.windows.5\cmd;' + $env:Path
$gh = Resolve-Tool -Name 'gh' -Fallback 'C:\Program Files\GitHub CLI\gh.exe'
if (-not $gh) {
    Stop-Script -Message 'GitHub CLI is not installed, so the public upload did not run. The local page is ready.' -Code 2
}
& $gh auth status 1>$null 2>$null
if ($LASTEXITCODE -ne 0) {
    Stop-Script -Message 'This PC is not logged in to GitHub, so the public upload did not run. The local page is ready.' -Code 2
}

$login = (& $gh api user --jq .login).Trim()
$id = (& $gh api user --jq .id).Trim()
if (-not $login -or -not $id) {
    Stop-Script -Message 'GitHub did not return the account name. Nothing was uploaded.' -Code 2
}

$git = Resolve-Tool -Name 'git' -Fallback 'C:\Users\ifrit\AppData\Local\grok\git\2.55.0.windows.5\cmd\git.exe'
if (-not $git) {
    Stop-Script -Message 'Git is not installed. Nothing was uploaded.' -Code 2
}

Push-Location $root
try {
    if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) {
        & $git init -b main
        if ($LASTEXITCODE -ne 0) { Stop-Script -Message 'Git could not start the folder. Nothing was uploaded.' -Code 2 }
    }
    & $git config user.name $login
    # GitHub's noreply form for accounts created after 18 July 2017.
    & $git config user.email "$id+$login@users.noreply.github.com"
    & $git add -- 'index.html' 'Publish-BuffMe.ps1' 'versions'
    $dirty = & $git status --porcelain
    if ($dirty) {
        & $git commit -m "Publish Buff Me packs"
        if ($LASTEXITCODE -ne 0) { Stop-Script -Message 'The local save failed. Nothing was uploaded.' -Code 2 }
    }
    $hasOrigin = & $git remote get-url origin 2>$null
    if (-not $hasOrigin) {
        & $gh repo create buffme-updates --public --source=. --remote=origin --push --description "Buff Me downloads for the Forever game."
        if ($LASTEXITCODE -ne 0) { Stop-Script -Message 'GitHub did not create the public page. Nothing new was left half-sent.' -Code 2 }
    }
    else {
        & $git push -u origin main
        if ($LASTEXITCODE -ne 0) { Stop-Script -Message 'GitHub refused the upload.' -Code 2 }
    }
}
finally {
    Pop-Location
}

foreach ($pack in $packs) {
    $version = Get-PackVersion -Zip $pack.FullName
    if (-not $version) { continue }
    $tag = "v$version"
    & $gh release view $tag --repo "$login/buffme-updates" 1>$null 2>$null
    if ($LASTEXITCODE -eq 0) { continue }
    & $gh release create $tag $pack.FullName --repo "$login/buffme-updates" --title "Buff Me $version" --notes "Install pack for the Forever game."
    if ($LASTEXITCODE -ne 0) {
        Stop-Script -Message "The page uploaded, but the $tag file did not." -Code 2
    }
}

$pagesBody = '{"build_type":"legacy","source":{"branch":"main","path":"/"}}'
$pagesFile = Join-Path $env:TEMP 'buffme-pages.json'
Set-Content -LiteralPath $pagesFile -Value $pagesBody -Encoding ascii
& $gh api --method POST -H "Accept: application/vnd.github+json" "/repos/$login/buffme-updates/pages" --input $pagesFile 1>$null 2>$null
Remove-Item -LiteralPath $pagesFile -Force -ErrorAction SilentlyContinue
# 409 means the page was already turned on. Either result leaves the files on GitHub.
Write-Output "Download page: https://$login.github.io/buffme-updates/"
Write-Output "Latest file: https://github.com/$login/buffme-updates/releases/latest"
exit 0
