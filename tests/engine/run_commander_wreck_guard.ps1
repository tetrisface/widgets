# Puts builders next to a commander wreck inside the real engine, without graphics, and prints what is left of it.
# The scenes alt_e, alt_r and alt_w try the area watches of Auto Unit Settings, which is loaded in both modes.
# Usage: pwsh tests/engine/run_commander_wreck_guard.ps1 -Mode with|without [-Scenes "turrets area"] [-Speed 2]
# "with" loads the Commander Wreck Guard widget; "without" is the control. A scene takes 5 to 60 s.
# A second run at the same time needs a -Port and a -Work folder of its own.
# The engine writes into a folder of its own (per mode) and only reads the game, the map and the
# engine from the installed client. See run_overkill_air.ps1 for -Priority.
param(
	[Parameter(Mandatory)][ValidateSet('with', 'without')][string]$Mode,
	[string]$Scenes = 'turrets fresh_wreck construction area patrol on_purpose_bots on_purpose_turrets alt_e alt_r alt_w',
	[int]$Speed = 2,
	[ValidateSet('BelowNormal', 'Normal')][string]$Priority = 'BelowNormal',
	[int]$Port = 8463,
	[string]$Data = "$env:LOCALAPPDATA\modlobby\data",
	[string]$Engine = "$env:LOCALAPPDATA\modlobby\data\engine\2026.09.03",
	[string]$Game = "$env:USERPROFILE\git\Beyond-All-Reason",
	[string]$Work = "$env:TEMP\commander_wreck_guard_$Mode"
)
$ErrorActionPreference = 'Stop'
$repo = Resolve-Path "$PSScriptRoot\..\.."
$map = 'supreme_isthmus_v2.1.sd7'
$tests = "$Work\LuaUI\Tests\commander_wreck_guard"

New-Item -ItemType Directory -Force "$Work\games", "$Work\maps", "$Work\testlog", "$Work\LuaUI\Widgets", $tests | Out-Null
if (-not (Test-Path "$Work\games\Beyond-All-Reason.sdd")) {
	New-Item -ItemType Junction -Path "$Work\games\Beyond-All-Reason.sdd" -Target $Game | Out-Null
}
if (-not (Test-Path "$Work\maps\$map")) {
	Copy-Item "$Data\maps\$map" "$Work\maps\$map"
}
Copy-Item "$Game\tools\headless_testing\springsettings.cfg" "$Work\springsettings.cfg"
Copy-Item "$PSScriptRoot\commander_wreck_guard.lua" "$tests\commander_wreck_guard.lua"
Copy-Item -Force "$repo\Widgets\auto_unit_settings.lua", "$repo\Widgets\helpers.lua" "$Work\LuaUI\Widgets"
if ($Mode -eq 'with') {
	Copy-Item -Force "$repo\Widgets\cmd_commander_wreck_guard.lua" "$Work\LuaUI\Widgets"
}
"return { speed = $Speed, scenes = '$Scenes' }" | Set-Content "$Work\LuaUI\commander_wreck_guard_config.lua"

(Get-Content -Raw "$PSScriptRoot\overkill_air_startscript.txt") -replace 'HostPort=\d+', "HostPort=$Port" `
	-replace 'runtestsheadless overkill_air', 'runtestsheadless commander_wreck_guard' | Set-Content "$Work\script.txt"

$process = Start-Process -FilePath "$Engine\spring-headless.exe" -PassThru -NoNewWindow `
	-RedirectStandardOutput "$Work\stdout.txt" -RedirectStandardError "$Work\stderr.txt" `
	-ArgumentList '--isolation', '--write-dir', "`"$Work`"", "`"$Work\script.txt`""
$process.PriorityClass = $Priority
$process.WaitForExit()

Select-String -Path "$Work\infolog.txt" -Pattern 'WRECK_GUARD|Commander Wreck Guard:|Test Runner\] (FAIL|ERROR)|Error in' | ForEach-Object { $_.Line -replace '^(\[[^\]]*\])+\s*', '' }
