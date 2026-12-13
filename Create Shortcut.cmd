@echo off
rem Makes a "Claude Usage" shortcut on the Desktop and starts the widget.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$d = [Environment]::GetFolderPath('Desktop'); $s = (New-Object -ComObject WScript.Shell).CreateShortcut(\"$d\Claude Usage.lnk\");" ^
  "$s.TargetPath = \"$env:WINDIR\System32\conhost.exe\";" ^
  "$s.Arguments = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"%~dp0UsageWidget.ps1\"';" ^
  "$s.WorkingDirectory = '%~dp0'; $s.IconLocation = \"$env:WINDIR\System32\imageres.dll,144\"; $s.Description = 'Claude Code usage widget'; $s.Save()"
start "" "%USERPROFILE%\Desktop\Claude Usage.lnk"
