param(
    [Parameter(Mandatory=$true)][string]$Binary,
    [Parameter(Mandatory=$true)][string]$Helper,
    [Parameter(Mandatory=$true)][string]$Resources,
    [Parameter(Mandatory=$true)][string]$OutDir,
    [string]$Iscc = "iscc.exe",
    [string]$SignTool = "signtool.exe",
    [string]$CertificateThumbprint = "",
    [string]$TimestampUrl = "http://timestamp.digicert.com"
)

$ErrorActionPreference = "Stop"
$Binary = (Resolve-Path $Binary).Path
$Helper = (Resolve-Path $Helper).Path
$Resources = (Resolve-Path $Resources).Path
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $here "..\..\..")).Path
$version = (Get-Content (Join-Path $repoRoot "VERSION") -Raw).Trim()
$out = New-Item -ItemType Directory -Force -Path $OutDir
$OutDir = $out.FullName
$stage = Join-Path $OutDir "stage"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $stage "Resources\helper") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $stage "nactopus-repo") | Out-Null
Copy-Item $Binary (Join-Path $stage "nactopus-installer.exe")
Copy-Item $Helper (Join-Path $stage "Resources\helper\nactopus-helper.exe")
Copy-Item (Join-Path $Resources "*") (Join-Path $stage "nactopus-repo") -Recurse
# Refuse private keys and stock pages in resources.
Get-ChildItem (Join-Path $stage "nactopus-repo") -Recurse -File | Where-Object { $_.FullName -notmatch '\\deps\\bin\\' } | ForEach-Object {
    $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
    $text = [System.Text.Encoding]::ASCII.GetString($bytes)
    if ($text.Contains("-----BEGIN") -and $text.Contains("PRIVATE KEY-----")) { throw "Private key material found in staged resources: $($_.FullName)" }
}

# The Rust app validates the repo root by checking for tools/deploy.py and loads
# the release policy from desktop/release/release-policy.json under that root.
# Refuse to build an installer whose staged resources would leave the packaged
# app unable to locate its bundled release files at runtime.
$requiredStaged = @(
    (Join-Path $stage "nactopus-repo\tools\deploy.py"),
    (Join-Path $stage "nactopus-repo\desktop\release\release-policy.json"),
    (Join-Path $stage "nactopus-repo\VERSION")
)
foreach ($required in $requiredStaged) {
    if (-not (Test-Path $required -PathType Leaf)) {
        throw "Staged resources are missing $($required.Substring($stage.Length + 1)); the packaged app cannot locate its bundled release files. Run stage_resources.py first."
    }
}

if (-not $CertificateThumbprint) {
    Write-Warning "Building unsigned Windows artifacts (local/fixture build only; not distributable)"
} else {
    if (-not (Get-Command $SignTool -ErrorAction SilentlyContinue)) {
        throw "signtool.exe not found but a certificate thumbprint was provided; install the Windows SDK or provide -SignTool with the full path."
    }
}
function Sign-File([string]$Path) {
    if (-not $CertificateThumbprint) { return }
    & $SignTool sign /sha1 $CertificateThumbprint /fd SHA256 /tr $TimestampUrl /td SHA256 $Path
    if ($LASTEXITCODE -ne 0) { throw "signtool sign failed for $Path" }
}

$innerExes = @(
    (Join-Path $stage "Resources\helper\nactopus-helper.exe"),
    (Join-Path $stage "nactopus-installer.exe")
)
foreach ($exe in $innerExes) { Sign-File $exe }

$icon = Join-Path $OutDir "nactopus.ico"
$pythonCmd = Get-Command python -ErrorAction SilentlyContinue
if (-not $pythonCmd) {
    $pythonCmd = Get-Command python3 -ErrorAction SilentlyContinue
}
if (-not $pythonCmd) {
    throw "python not found on PATH; install Python 3.10+ to generate the Windows icon container."
}
& $pythonCmd.Source (Join-Path $repoRoot "desktop\packaging\common\make_ico.py") (Join-Path $repoRoot "ui\assets\nactopus-logo.png") $icon
if ($LASTEXITCODE -ne 0) { throw "icon generation failed" }

$iss = Join-Path $here "nactopus-installer.iss"
$baseName = "Nactopus-Installer-$version-Windows-x64-setup"
$isccArgs = @(
    "/DAppVersion=$version",
    "/DSourceDir=$stage",
    "/DOutputDir=$OutDir",
    "/DOutputBaseFilename=$baseName",
    "/DSetupIconFile=$icon"
)
if (-not (Get-Command $Iscc -ErrorAction SilentlyContinue)) {
    $candidate = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
    if (Test-Path $candidate) { $Iscc = $candidate }
    else { throw "iscc.exe not found; install Inno Setup 6.3.2" }
}
& $Iscc $iss @isccArgs
if ($LASTEXITCODE -ne 0) { throw "ISCC failed" }
$setup = Join-Path $OutDir "$baseName.exe"
Sign-File $setup
if ($CertificateThumbprint) {
    $sig = Get-AuthenticodeSignature $setup
    if ($sig.Status -ne "Valid") { throw "final setup signature is not valid: $($sig.Status)" }
    foreach ($exe in $innerExes) {
        $sig = Get-AuthenticodeSignature $exe
        if ($sig.Status -ne "Valid") { throw "inner executable signature is not valid: $($sig.Status)" }
    }
}
$hashes = Get-FileHash -Algorithm SHA256 -Path $setup
"$($hashes.Hash.ToLower())  $(Split-Path -Leaf $setup)" | Set-Content -Encoding ASCII (Join-Path $OutDir "SHA256SUMS")
Write-Host "Windows artifacts in $OutDir"
Get-Item $setup | Format-List Name,Length
