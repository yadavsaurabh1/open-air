# Downloads Xray and ByeDPI for Windows into build\helpers\windows.
# The Windows build runs this on its own when the files are missing.
#   powershell -ExecutionPolicy Bypass -File tools\fetch_helpers.ps1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$XrayVersion = 'v26.11.9'
$ByeDpiVersion = '0.17.3'
$WintunSha256 = '07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'build\helpers\windows'
$work = Join-Path $root 'build\helpers\src'
New-Item -ItemType Directory -Force $out, $work | Out-Null

function Get-Zip($url, $name) {
  $zip = Join-Path $work "$name.zip"
  $dir = Join-Path $work $name
  Invoke-WebRequest -UseBasicParsing $url -OutFile $zip
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  Expand-Archive $zip $dir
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

Write-Host "Done: $out"
