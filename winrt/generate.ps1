# Generates the Swift projections of the WinRT APIs listed in projections.json with swift-winrt.
# Output: winrt/.generated/Sources/<module> for each projected module, plus winrt/.generated/CWinAppSDK
# with the Windows App SDK bootstrap header and DLLs.
$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$Config = Get-Content -Path "$Root\projections.json" | ConvertFrom-Json
$Packages = Join-Path $Root ".packages"
$Output = Join-Path $Root ".generated"

$Nuget = Join-Path $env:TEMP "nuget.exe"
if (-not (Test-Path $Nuget)) {
    Invoke-WebRequest -Uri "https://dist.nuget.org/win-x86-commandline/latest/nuget.exe" -OutFile $Nuget
}

New-Item -ItemType Directory -Force -Path $Packages | Out-Null
$Lines = @('<?xml version="1.0" encoding="utf-8"?>', '<packages>')
$Lines += "  <package id=""TheBrowserCompany.SwiftWinRT"" version=""$($Config.'swift-winrt')"" />"
foreach ($p in $Config.packages) { $Lines += "  <package id=""$($p.id)"" version=""$($p.version)"" />" }
$Lines += '</packages>'
$Lines | Out-File -FilePath "$Packages\packages.config" -Encoding ascii
& $Nuget restore "$Packages\packages.config" -PackagesDirectory $Packages
if ($LASTEXITCODE -ne 0) { throw "nuget restore failed" }

if (Test-Path $Output) { Remove-Item -Recurse -Force $Output }
$Rsp = @("-output $Output")
foreach ($i in $Config.include) { $Rsp += "-include $i" }
foreach ($e in $Config.exclude) { $Rsp += "-exclude $e" }
foreach ($p in $Config.packages) {
    Get-ChildItem -Path "$Packages\$($p.id).$($p.version)" -Filter *.winmd -Recurse | ForEach-Object { $Rsp += "-input $($_.FullName)" }
}
$Rsp | Out-File -FilePath "$Root\swift-winrt.rsp" -Encoding ascii

$SwiftWinRT = "$Packages\TheBrowserCompany.SwiftWinRT.$($Config.'swift-winrt')\bin\swiftwinrt.exe"
& $SwiftWinRT "@$Root\swift-winrt.rsp"
if ($LASTEXITCODE -ne 0) { throw "swiftwinrt failed with $LASTEXITCODE" }

# Windows App SDK bootstrap: header, version info and the bootstrap DLL for each architecture.
$Sdk = Get-ChildItem -Path $Packages -Directory -Filter "Microsoft.WindowsAppSDK.*" | Select-Object -First 1
$CSdk = Join-Path $Output "CWinAppSDK"
New-Item -ItemType Directory -Force -Path "$CSdk\include" | Out-Null
Copy-Item "$($Sdk.FullName)\include\MddBootstrap.h", "$($Sdk.FullName)\include\WindowsAppSDK-VersionInfo.h" "$CSdk\include\"
foreach ($arch in @("x64", "arm64")) {
    New-Item -ItemType Directory -Force -Path "$CSdk\bin\$arch" | Out-Null
    Copy-Item "$($Sdk.FullName)\runtimes\win-$arch\native\Microsoft.WindowsAppRuntime.Bootstrap.dll" "$CSdk\bin\$arch\"
}
Get-ChildItem -Path $Output -Recurse -Directory -Depth 1 | ForEach-Object { Write-Host $_.FullName }
