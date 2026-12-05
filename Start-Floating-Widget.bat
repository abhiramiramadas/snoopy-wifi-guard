@echo off
cd /d "%~dp0"
if not exist "%~dp0MonitorData" mkdir "%~dp0MonitorData"
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -Command "try { & '%~dp0WiFiGuard.ps1' } catch { $m = ($_ | Out-String); Set-Content -Path '%~dp0MonitorData\startup-error.txt' -Value $m; Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show(('Wi-Fi Guard could not start.' + [char]10 + [char]10 + $m.Substring(0, [Math]::Min(700, $m.Length)) + [char]10 + 'Full text: MonitorData\startup-error.txt'), 'Wi-Fi Guard') }"
exit
