# Plays an Eco Build Orders plan inside the real engine, without graphics, and prints what the engine
# reached next to what the model said: one line per 15 seconds, then the units built.
# Usage: pwsh tests/engine/run_eco_build_order.ps1 [-Horizon 300] [-Speed 10] [-Wait] [-Trace] [-Replay file.sdfz]
# -Replay takes the map and the mod options, tweaks included, from a replay: the run is then of the
# setup that game had, with one player on team 0.
# -Priority Normal is for a run next to a game that is watched, not played: at the default,
# BelowNormal, a running game leaves the engine almost no processor time.
# -Wait holds the run back until no game is running and 12 GB of memory are free: the engine needs
# several GB. -Trace adds every order given, and at each sample what is under construction and
# what each builder does. The engine writes into a folder of its own and only reads the game, the map and the
# engine from the installed client.
param(
	[int]$Horizon = 300,
	[int]$Speed = 10,
	[int]$Plays = 4000,
	[int]$Walks = 6,
	[switch]$Wait,
	[switch]$Trace,
	[string]$Replay,
	[ValidateSet('BelowNormal', 'Normal')][string]$Priority = 'BelowNormal',
	[string]$Data = "$env:LOCALAPPDATA\modlobby\data",
	[string]$Engine = "$env:LOCALAPPDATA\modlobby\data\engine\2026.09.03",
	[string]$Game = "$env:USERPROFILE\git\Beyond-All-Reason",
	[string]$Work = "$env:TEMP\eco_build_order",
	[string]$Test = "$PSScriptRoot\eco_build_order.lua"
)
$ErrorActionPreference = 'Stop'
$repo = Resolve-Path "$PSScriptRoot\..\.."
$map = 'supreme_isthmus_v2.1.sd7'
$script = Get-Content -Raw "$PSScriptRoot\eco_build_order_startscript.txt"
if ($Replay) {
	# A replay is gzip: a header, then the start script of its game.
	$reader = [System.IO.BinaryReader]::new([System.IO.Compression.GZipStream]::new([System.IO.File]::OpenRead($Replay), [System.IO.Compression.CompressionMode]::Decompress))
	$header = $reader.ReadBytes(352)
	[void]$reader.ReadBytes([BitConverter]::ToInt32($header, 20) - 352)
	$played = [System.Text.Encoding]::UTF8.GetString($reader.ReadBytes([BitConverter]::ToInt32($header, 304)))
	$reader.Dispose()
	$options = [regex]::Match($played, '(?is)\[modoptions\]\s*\{([^{}]*)\}').Groups[1].Value
	$options = [regex]::Replace($options, '(?im)^\s*(debugcommands|deathmode)=[^;]*;\s*', '')
	$mapName = [regex]::Match($played, '(?i)mapname=([^;]*);').Groups[1].Value
	$map = ($mapName.ToLower() -replace ' ', '_') + '.sd7'
	$script = [regex]::Replace($script, 'MapName=[^;]*;', { "MapName=$mapName;" })
	$script = [regex]::Replace($script, '(?s)\[MODOPTIONS\]\s*\{', { param($found) $found.Value + "`n" + $options })
}

while ($Wait -and ((Get-Process spring -ErrorAction SilentlyContinue) -or (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory -lt 12GB / 1KB)) {
	Start-Sleep -Seconds 30
}

$include = "$Work\LuaUI\Widgets\gui_eco_build_orders\include"
New-Item -ItemType Directory -Force "$Work\games", "$Work\maps", "$Work\testlog", $include, "$Work\LuaUI\Tests\eco_build_order" | Out-Null
if (-not (Test-Path "$Work\games\Beyond-All-Reason.sdd")) {
	New-Item -ItemType Junction -Path "$Work\games\Beyond-All-Reason.sdd" -Target $Game | Out-Null
}
if (-not (Test-Path "$Work\maps\$map")) {
	Copy-Item "$Data\maps\$map" "$Work\maps\$map"
}
Copy-Item "$Game\tools\headless_testing\springsettings.cfg" "$Work\springsettings.cfg"
Copy-Item $Test "$Work\LuaUI\Tests\eco_build_order\eco_build_order.lua"
# Only the modules: the widget itself has nothing to draw here.
Copy-Item -Force "$repo\Widgets\gui_eco_build_orders\include\*.lua" $include
"return { horizon = $Horizon, speed = $Speed, plays = $Plays, walks = $Walks, trace = $($Trace.ToString().ToLower()) }" | Set-Content "$Work\LuaUI\eco_build_order_config.lua"
$script | Set-Content "$Work\script.txt"

$process = Start-Process -FilePath "$Engine\spring-headless.exe" -PassThru -NoNewWindow `
	-RedirectStandardOutput "$Work\stdout.txt" -RedirectStandardError "$Work\stderr.txt" `
	-ArgumentList '--isolation', '--write-dir', "`"$Work`"", "`"$Work\script.txt`""
$process.PriorityClass = $Priority
$process.WaitForExit()

Select-String -Path "$Work\infolog.txt" -Pattern 'ECO_ORDER' | ForEach-Object { $_.Line -replace '^.*ECO_ORDER ', '' }
Select-String -Path "$Work\infolog.txt" -Pattern 'eco_build_order.*(FAIL|ERROR|error)' | ForEach-Object { $_.Line }
