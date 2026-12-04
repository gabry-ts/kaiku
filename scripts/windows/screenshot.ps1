# Starts the debug build of Kaiku for Windows and saves a screenshot of the screen to kaiku-windows.png.
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Exe = Join-Path $Root ".build\debug\KaikuWin.exe"
Copy-Item (Join-Path $Root "winrt\generated\bin\x64\Microsoft.WindowsAppRuntime.Bootstrap.dll") (Split-Path $Exe)

$Installer = Join-Path $env:TEMP "windowsappruntimeinstall-x64.exe"
Invoke-WebRequest -Uri "https://aka.ms/windowsappsdk/1.7/latest/windowsappruntimeinstall-x64.exe" -OutFile $Installer
& $Installer --quiet --force
Start-Sleep -Seconds 5

(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Seconds 2
$App = Start-Process -FilePath $Exe -PassThru -RedirectStandardError (Join-Path $Root "kaiku-stderr.txt")
Start-Sleep -Seconds 15
if ($App.HasExited) { Write-Host "Kaiku exited with $($App.ExitCode)" } else { $App.Refresh(); Write-Host "Kaiku window: $($App.MainWindowHandle) $($App.MainWindowTitle)" }
Get-Content (Join-Path $Root "kaiku-stderr.txt") -ErrorAction SilentlyContinue | Write-Host

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$Bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$Bitmap = New-Object System.Drawing.Bitmap $Bounds.Width, $Bounds.Height
$Graphics = [System.Drawing.Graphics]::FromImage($Bitmap)
$Graphics.CopyFromScreen($Bounds.Location, [System.Drawing.Point]::Empty, $Bounds.Size)
$Bitmap.Save((Join-Path $Root "kaiku-windows.png"), [System.Drawing.Imaging.ImageFormat]::Png)
if (-not $App.HasExited) { Stop-Process -Id $App.Id -Force }
