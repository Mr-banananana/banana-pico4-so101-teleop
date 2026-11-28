$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$root = Split-Path -Parent $PSScriptRoot
$toolsDir = Join-Path $root 'artifacts\pico-teleop\tools'
$venv = Join-Path $root '.venv-so101-hardware'
$python = Join-Path $venv 'Scripts\python.exe'
$requirements = Join-Path $root 'requirements-pico-teleop.txt'
$stamp = Join-Path $venv '.requirements-pico-teleop.txt'
$uv = Join-Path $toolsDir 'uv.exe'
$adbDir = Join-Path $toolsDir 'platform-tools'

function Get-Sha256($Path) {
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
    finally { $sha.Dispose(); $stream.Dispose() }
}

function Install-VerifiedZip($Urls, $Sha256, $Entry, $Destination) {
    New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null
    $staging = Join-Path (Get-Item -LiteralPath $toolsDir).FullName ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $staging | Out-Null
    try {
        $archive = Join-Path $staging 'download.zip'
        $downloaded = $false
        foreach ($url in $Urls) {
            try {
                Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing -TimeoutSec 90
                $downloaded = $true
                break
            } catch {
                Write-Warning "Download failed: $url"
            }
        }
        if (!$downloaded) { throw 'Could not download the component. Check your internet connection and try again.' }
        if ((Get-Sha256 $archive) -ne $Sha256) {
            throw 'Download checksum did not match.'
        }
        $unpacked = Join-Path $staging 'unpacked'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $unpacked)
        $source = Join-Path $unpacked $Entry
        if (!(Test-Path -LiteralPath $source)) { throw "Download did not contain $Entry." }
        if (!(Test-Path -LiteralPath $Destination)) {
            Move-Item -LiteralPath $source -Destination $Destination
        }
    } finally {
        $resolved = (Get-Item -LiteralPath $staging).FullName
        $parent = (Get-Item -LiteralPath $toolsDir).FullName.TrimEnd('\') + '\'
        if ($resolved.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Force -Recurse
        }
    }
}

function Initialize-Uv {
    if (!(Test-Path -LiteralPath $uv -PathType Leaf)) {
        Write-Host 'Downloading the local Python environment manager...'
        $asset = 'astral-sh/uv/releases/download/0.13.10/uv-x86_64-pc-windows-msvc.zip'
        Install-VerifiedZip @("https://github.com/$asset", "https://releases.astral.sh/github/$asset") `
            '297b3881fe1adfb922becc2c1613202abb41dc83ea5ff43d472aa087ca1f8683' 'uv.exe' $uv
    }
}

try {
    $env:UV_PYTHON_INSTALL_DIR = Join-Path $toolsDir 'python'
    $env:UV_CACHE_DIR = Join-Path $toolsDir 'uv-cache'
    $env:UV_PYTHON_INSTALL_REGISTRY = '0'
    $env:UV_NO_CONFIG = '1'
    if (!(Test-Path -LiteralPath $python -PathType Leaf)) {
        Initialize-Uv
        Write-Host 'Preparing project-local Python 3.12...'
        & $uv venv --managed-python --python cpython-3.12-windows-x86_64 $venv
        if ($LASTEXITCODE -ne 0) { throw 'Could not prepare Python 3.12.' }
    }

    & $python -c 'import sys; raise SystemExit(0 if sys.version_info[:2] == (3, 12) else 1)'
    if ($LASTEXITCODE -ne 0) { throw 'The existing .venv-so101-hardware is not usable. Rename it and retry.' }

    if (!(Test-Path -LiteralPath $stamp -PathType Leaf) -or
        (Get-Sha256 $stamp) -ne (Get-Sha256 $requirements)) {
        Initialize-Uv
        Write-Host 'Installing teleoperation dependencies...'
        & $uv pip install --python $python --only-binary ':all:' -r $requirements
        if ($LASTEXITCODE -ne 0) { throw 'Could not install teleoperation dependencies.' }
        Copy-Item -LiteralPath $requirements -Destination $stamp -Force
    }

    if (!(Test-Path -LiteralPath (Join-Path $adbDir 'adb.exe') -PathType Leaf) -and
        !(Get-Command adb.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        try {
            Write-Host 'Downloading Android Platform Tools for PICO USB...'
            Install-VerifiedZip @('https://dl.google.com/android/repository/platform-tools_r37.0.3-win.zip') `
                '89d108360a3bf2924d3bea837239edaccc22fd6ff5befd3787c4348a9fe4f09d' 'platform-tools' $adbDir
        } catch {
            Write-Warning "PICO USB setup: $_. The desktop will still open. Relaunch after network access is restored to retry."
        }
    }
} catch {
    Write-Host "PICO setup failed: $_" -ForegroundColor Red
    exit 1
}
exit 0
