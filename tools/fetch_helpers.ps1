#    OpenAir
#    Copyright (C) 2026 Saurabh Kumar Yadav
#
#    This program is free software: you can redistribute it and/or modify
#    it under the terms of the GNU General Public License as published by
#    the Free Software Foundation, either version 3 of the License, or
#    (at your option) any later version.
#
#    This program is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU General Public License for more details.
#
#    You should have received a copy of the GNU General Public License
#    along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
#    Works based on this file, AI rewrites included, stay under this license and must keep
#    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

# Downloads Xray, ByeDPI, Wintun and WinDivert for Windows into build\helpers\windows, and builds
# usque there (needs Go).
# The Windows build runs this on its own when the files are missing.
#   powershell -ExecutionPolicy Bypass -File tools\fetch_helpers.ps1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$XrayVersion = 'v26.11.9'
$ByeDpiVersion = '0.17.3'
$UsqueVersion = '5.0.0'
$UsqueSha256 = '25b1e2ef04498ab839bf11bb7d005f2f147e9f5dd4b1607ab1f90ddf2dab2a06' # of the source
$WintunSha256 = '07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51'
$WinDivertVersion = '2.2.2'
$WinDivertSha256 = '63cb41763bb4b20f600b6de04e991a9c2be73279e317d4d82f237b150c5f3f15'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'build\helpers\windows'
$work = Join-Path $root 'build\helpers\src'
New-Item -ItemType Directory -Force $out, $work | Out-Null
# Expand-Archive and Get-FileHash break in Windows PowerShell when PowerShell 7's modules are on the
# path (GitHub's runners), so zips and hashes go through .NET directly
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Assert-Sha256($path, $want) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $stream = [IO.File]::OpenRead($path)
  try { $hash = -join ($sha.ComputeHash($stream) | ForEach-Object { $_.ToString('x2') }) } finally { $stream.Dispose() }
  if ($hash -ne $want) { throw "$(Split-Path -Leaf $path) checksum mismatch" }
}

function Get-Zip($url, $name) {
  $zip = Join-Path $work "$name.zip"
  $dir = Join-Path $work $name
  Invoke-WebRequest -UseBasicParsing $url -OutFile $zip
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  [IO.Compression.ZipFile]::ExtractToDirectory($zip, $dir)
  $dir
}

$arm = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64'
$asset = if ($arm) { 'Xray-windows-arm64-v8a.zip' } else { 'Xray-windows-64.zip' }
$dir = Get-Zip "https://github.com/XTLS/Xray-core/releases/download/$XrayVersion/$asset" 'xray'
Copy-Item (Join-Path $dir 'xray.exe') $out -Force

# usque: WARP over MASQUE. Built from source, because 5.0.0 can't send UDP through its SOCKS port;
# see fetch_helpers.sh
if (-not (Get-Command go -ErrorAction SilentlyContinue)) { throw 'Go is needed to build usque: https://go.dev/dl' }
$dir = Get-Zip "https://github.com/Diniboy1123/usque/archive/refs/tags/v$UsqueVersion.zip" 'usque'
Assert-Sha256 (Join-Path $work 'usque.zip') $UsqueSha256
$env:CGO_ENABLED = '0'
Push-Location (Join-Path $dir "usque-$UsqueVersion")
try {
  # git apply skips every file without a word when it runs inside another repository
  $env:GIT_CEILING_DIRECTORIES = $dir
  git apply --ignore-whitespace (Join-Path $PSScriptRoot 'usque.patch')
  if ($LASTEXITCODE -ne 0) { throw 'usque.patch does not apply' }
  if (-not (Select-String -Quiet -SimpleMatch 'func (a *udpAssoc) claim' 'internal\socks5_udp.go')) { throw 'usque.patch was not applied' }
  go build -trimpath -buildvcs=false -ldflags "-s -w -X github.com/Diniboy1123/usque/cmd.version=v$UsqueVersion-openair" -o (Join-Path $out 'usque.exe') .
  if ($LASTEXITCODE -ne 0) { throw 'usque did not build' }
} finally { Pop-Location; Remove-Item Env:GIT_CEILING_DIRECTORIES -ErrorAction SilentlyContinue }

$name = "byedpi-$($ByeDpiVersion.Substring(2))-x86_64-w64.zip"
$dir = Get-Zip "https://github.com/hufrea/byedpi/releases/download/v$ByeDpiVersion/$name" 'byedpi'
$exe = Get-ChildItem $dir -Recurse -Filter 'ciadpi*.exe' | Select-Object -First 1
if (-not $exe) { throw "No ciadpi.exe in $name" }
Copy-Item $exe.FullName (Join-Path $out 'ciadpi.exe') -Force
Get-ChildItem $exe.DirectoryName -Filter '*.dll' | Copy-Item -Destination $out -Force

# Xray's system-wide tunnel (TUN) on Windows needs Wintun next to xray.exe.
$dir = Get-Zip 'https://www.wintun.net/builds/wintun-0.14.1.zip' 'wintun'
Assert-Sha256 (Join-Path $work 'wintun.zip') $WintunSha256
$wintunArch = if ($arm) { 'arm64' } else { 'amd64' }
Copy-Item (Join-Path $dir "wintun\bin\$wintunArch\wintun.dll") $out -Force

# openair-divert (Unblock's packet-level half) talks to the WinDivert driver. The driver and DLL
# ship next to it; the header and import library stay in src for the build.
$dir = Get-Zip "https://github.com/basil00/WinDivert/releases/download/v$WinDivertVersion/WinDivert-$WinDivertVersion-A.zip" 'windivert'
Assert-Sha256 (Join-Path $work 'windivert.zip') $WinDivertSha256
$wd = Join-Path $dir "WinDivert-$WinDivertVersion-A"
Copy-Item (Join-Path $wd 'x64\WinDivert.dll'), (Join-Path $wd 'x64\WinDivert64.sys') $out -Force

Write-Host "Done: $out"
