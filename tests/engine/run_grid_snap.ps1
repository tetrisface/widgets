# Drives the Grid Snap widget in the real engine with a scripted mouse and prints one line per scene.
# Usage: pwsh tests/engine/run_grid_snap.ps1 [-Scenes "box move slice phoenix load"] [-Pictures]
# Without -Pictures the engine runs without graphics. With it a game window opens beside the screens,
# and pictures of the scenes are saved in the work folder.
# The engine writes into a folder of its own and only reads the game, the map and the engine.
param(
	[string]$Scenes = 'box move slice phoenix load',
	[switch]$Pictures,
	[int]$Speed = 2,
	[int]$Port = 8467,
	[int]$TimeoutSeconds = 300,
	[string]$Data = "$env:LOCALAPPDATA\modlobby\data",
	[string]$Engine = "$env:LOCALAPPDATA\modlobby\data\engine\2026.09.03",
	[string]$Game = "$env:USERPROFILE\git\Beyond-All-Reason",
	[string]$Work = "$env:TEMP\grid_snap_run"
)
$ErrorActionPreference = 'Stop'
if (Get-Process spring -ErrorAction SilentlyContinue) { throw 'A game is open.' }
$repo = Resolve-Path "$PSScriptRoot\..\.."
$map = 'supreme_isthmus_v2.1.sd7'
$tests = "$Work\LuaUI\Tests\grid_snap"
$widget = "$Work\LuaUI\Widgets\cmd_grid_snap"

New-Item -ItemType Directory -Force "$Work\games", "$Work\maps", "$Work\testlog", "$widget\include", $tests | Out-Null
if (-not (Test-Path "$Work\games\Beyond-All-Reason.sdd")) {
	New-Item -ItemType Junction -Path "$Work\games\Beyond-All-Reason.sdd" -Target $Game | Out-Null
}
if (-not (Test-Path "$Work\maps\$map")) { Copy-Item "$Data\maps\$map" "$Work\maps\$map" }
Get-ChildItem "$Work\LuaUI\Widgets" -Filter *.png | Remove-Item -Force
Copy-Item "$PSScriptRoot\grid_snap.lua" "$tests\grid_snap.lua"
Copy-Item -Force "$repo\Widgets\cmd_grid_snap\include\*.lua" "$widget\include"
Copy-Item -Force "$repo\Widgets\phoenix_engine.lua", "$repo\Widgets\helpers.lua" "$Work\LuaUI\Widgets"
Copy-Item -Force -Recurse "$repo\Widgets\phoenix_engine" "$Work\LuaUI\Widgets"
(Get-Content -Raw "$repo\Widgets\cmd_grid_snap\cmd_grid_snap.lua") + "`n" + (Get-Content -Raw "$PSScriptRoot\grid_snap_probe.lua") | Set-Content "$widget\cmd_grid_snap.lua"
"return { speed = $Speed, scenes = '$Scenes', pictures = $($Pictures.ToString().ToLower()) }" | Set-Content "$Work\LuaUI\grid_snap_config.lua"
(Get-Content -Raw "$PSScriptRoot\overkill_air_startscript.txt") -replace 'HostPort=\d+', "HostPort=$Port" `
	-replace 'runtestsheadless overkill_air', 'runtestsheadless grid_snap' | Set-Content "$Work\script.txt"

$settings = Get-Content "$Game\tools\headless_testing\springsettings.cfg"
if ($Pictures) {
	Copy-Item -Force "$repo\Widgets\gui_building_grid_gl4.lua" "$Work\LuaUI\Widgets"
	Add-Type -AssemblyName System.Windows.Forms
	$right = ([System.Windows.Forms.Screen]::AllScreens | ForEach-Object { $_.Bounds.Right } | Measure-Object -Maximum).Maximum
	$settings += 'Fullscreen = 0', 'XResolutionWindowed = 1600', 'YResolutionWindowed = 900', 'WindowState = 0', 'snd_volmaster = 0',
		"WindowPosX = $($right + 200)", 'WindowPosY = 100', 'VSync = 1', 'MinimizeOnFocusLoss = 0'
	$env:SDL_WINDOW_NO_ACTIVATION_WHEN_SHOWN = '1' # SDL 2.0.18: show the window without making it the active one
}
$settings | Set-Content "$Work\springsettings.cfg"
Remove-Item -Force "$Work\infolog.txt" -ErrorAction SilentlyContinue

$exe = if ($Pictures) { 'spring.exe' } else { 'spring-headless.exe' }
$process = Start-Process -FilePath "$Engine\$exe" -PassThru -NoNewWindow:(-not $Pictures) `
	-RedirectStandardOutput "$Work\stdout.txt" -RedirectStandardError "$Work\stderr.txt" `
	-ArgumentList '--isolation', '--write-dir', "`"$Work`"", '--config', "`"$Work\springsettings.cfg`"", "`"$Work\script.txt`""
$process.PriorityClass = 'BelowNormal'
if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
	$process.Kill()
	'TIMEOUT: the engine was stopped'
}

Select-String -Path "$Work\infolog.txt" -Pattern 'GRID_SNAP|Grid Snap|cmd_grid_snap|phoenix_engine|Test Runner\] (FAIL|ERROR)|Error in|Sandbox error|oversized' |
	Where-Object { $_.Line -notmatch 'Loading widget' } | Select-Object -First 60 | ForEach-Object { $_.Line -replace '^(\[[^\]]*\])+\s*', '' }
Get-ChildItem "$Work\LuaUI\Widgets" -Filter *.png | ForEach-Object { $_.FullName }
