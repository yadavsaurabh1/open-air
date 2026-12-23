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

# Downloads Xray, usque, ByeDPI, Wintun and WinDivert for Windows into build\helpers\windows.
# The Windows build runs this on its own when the files are missing.
#   powershell -ExecutionPolicy Bypass -File tools\fetch_helpers.ps1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$XrayVersion = 'v26.11.9'
$ByeDpiVersion = '0.17.3'
$UsqueVersion = '5.0.0'
$UsqueSha256 = @{
  amd64 = '0d0f9d9083386a3e73922839d9ade8bcdd1347d12534a5b944e1850865484dd3'
  arm64 = '8c20edf97429bc94991bacb95f8569d3869a3b840078b7d1bcce5b6a2ba924f7'
}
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

# usque: WARP over MASQUE
$usqueArch = if ($arm) { 'arm64' } else { 'amd64' }
$dir = Get-Zip "https://github.com/Diniboy1123/usque/releases/download/v$UsqueVersion/usque_$($UsqueVersion)_windows_$usqueArch.zip" 'usque'
Assert-Sha256 (Join-Path $work 'usque.zip') $UsqueSha256[$usqueArch]
Copy-Item (Join-Path $dir 'usque.exe') $out -Force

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
