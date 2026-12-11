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

# Downloads Xray, ByeDPI, Wintun and WinDivert for Windows into build\helpers\windows.
# The Windows build runs this on its own when the files are missing.
#   powershell -ExecutionPolicy Bypass -File tools\fetch_helpers.ps1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$XrayVersion = 'v26.11.9'
$ByeDpiVersion = '0.17.3'
$WintunSha256 = '07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51'
$WinDivertVersion = '2.2.2'
$WinDivertSha256 = '63cb41763bb4b20f600b6de04e991a9c2be73279e317d4d82f237b150c5f3f15'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'build\helpers\windows'
$work = Join-Path $root 'build\helpers\src'
New-Item -ItemType Directory -Force $out, $work | Out-Null
# Expand-Archive breaks in Windows PowerShell when PowerShell 7's modules are on the path (GitHub's runners)
Add-Type -AssemblyName System.IO.Compression.FileSystem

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

$name = "byedpi-$($ByeDpiVersion.Substring(2))-x86_64-w64.zip"
$dir = Get-Zip "https://github.com/hufrea/byedpi/releases/download/v$ByeDpiVersion/$name" 'byedpi'
$exe = Get-ChildItem $dir -Recurse -Filter 'ciadpi*.exe' | Select-Object -First 1
if (-not $exe) { throw "No ciadpi.exe in $name" }
Copy-Item $exe.FullName (Join-Path $out 'ciadpi.exe') -Force
Get-ChildItem $exe.DirectoryName -Filter '*.dll' | Copy-Item -Destination $out -Force

# Xray's system-wide tunnel (TUN) on Windows needs Wintun next to xray.exe.
$dir = Get-Zip 'https://www.wintun.net/builds/wintun-0.14.1.zip' 'wintun'
if ((Get-FileHash (Join-Path $work 'wintun.zip') -Algorithm SHA256).Hash -ne $WintunSha256) { throw 'wintun.zip checksum mismatch' }
$wintunArch = if ($arm) { 'arm64' } else { 'amd64' }
Copy-Item (Join-Path $dir "wintun\bin\$wintunArch\wintun.dll") $out -Force

# openair-divert (Unblock's packet-level half) talks to the WinDivert driver. The driver and DLL
# ship next to it; the header and import library stay in src for the build.
$dir = Get-Zip "https://github.com/basil00/WinDivert/releases/download/v$WinDivertVersion/WinDivert-$WinDivertVersion-A.zip" 'windivert'
if ((Get-FileHash (Join-Path $work 'windivert.zip') -Algorithm SHA256).Hash -ne $WinDivertSha256) { throw 'WinDivert zip checksum mismatch' }
$wd = Join-Path $dir "WinDivert-$WinDivertVersion-A"
Copy-Item (Join-Path $wd 'x64\WinDivert.dll'), (Join-Path $wd 'x64\WinDivert64.sys') $out -Force

Write-Host "Done: $out"
