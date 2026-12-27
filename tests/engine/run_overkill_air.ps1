# Fights fighter battles inside the real engine, without graphics, and prints one line per battle.
# Usage: pwsh tests/engine/run_overkill_air.ps1 -Mode with|without [-Battles 20] [-Count 30] [-EnemyCount 30] [-Unit armfig] [-Enemy armfig]
# "with" loads the Overkill Prevention widget for team 0; "without" is the control.
# -Sight own: a team sees what its planes see. -Sight radar: each team also has a radar tower that
# covers the field, so it knows where the enemy planes are before it sees them. -Sight all: both
# teams see the whole map.
# -Replay takes the mod options, tweaks included, from a replay: the planes are then those of
# the game that replay is of.
# A second run at the same time needs a -Port and a -Work folder of its own.
# The engine writes into a folder of its own (per mode) and only reads the game, the map and the
# engine from the installed client. It runs at low priority: a game may be running.
# -Priority Normal is for a run next to a game that is watched, not played: at the default,
# the engine gets almost no processor time then.
param(
	[Parameter(Mandatory)][ValidateSet('with', 'without')][string]$Mode,
	[int]$Battles = 20,
	[int]$Count = 30,
	[int]$EnemyCount = $Count,
	[string]$Unit = 'armfig',
	[string]$Enemy = $Unit,
	[int]$Seed = 1,
	[int]$Speed = 2,
	[ValidateSet('own', 'radar', 'all')][string]$Sight = 'own',
	[ValidateSet('BelowNormal', 'Normal')][string]$Priority = 'BelowNormal',
	[string]$Replay,
	[int]$Port = 8453,
	[string]$Data = "$env:LOCALAPPDATA\modlobby\data",
	[string]$Engine = "$env:LOCALAPPDATA\modlobby\data\engine\2026.09.03",
	[string]$Game = "$env:USERPROFILE\git\Beyond-All-Reason",
	[string]$Work = "$env:TEMP\overkill_air_$Mode",
	[string]$Test = "$PSScriptRoot\overkill_air_battle.lua"
)
$ErrorActionPreference = 'Stop'
$repo = Resolve-Path "$PSScriptRoot\..\.."
$map = 'supreme_isthmus_v2.1.sd7'

New-Item -ItemType Directory -Force "$Work\games", "$Work\maps", "$Work\testlog", "$Work\LuaUI\Widgets", "$Work\LuaUI\Tests\overkill_air" | Out-Null
if (-not (Test-Path "$Work\games\Beyond-All-Reason.sdd")) {
	New-Item -ItemType Junction -Path "$Work\games\Beyond-All-Reason.sdd" -Target $Game | Out-Null
}
if (-not (Test-Path "$Work\maps\$map")) {
	Copy-Item "$Data\maps\$map" "$Work\maps\$map"
}
Copy-Item "$Game\tools\headless_testing\springsettings.cfg" "$Work\springsettings.cfg"
Copy-Item $Test "$Work\LuaUI\Tests\overkill_air\overkill_air_battle.lua"
if ($Mode -eq 'with') {
	Copy-Item -Recurse -Force "$repo\Widgets\unit_overkill_prevention" "$Work\LuaUI\Widgets"
}
@"
return { battles = $Battles, count = $Count, enemyCount = $EnemyCount, unit = '$Unit', enemy = '$Enemy', seed = $Seed, speed = $Speed,
	spread = 25, apart = 3600, maxFrames = 5400, radar = $(if ($Sight -eq 'radar') { "'armrad'" } else { 'false' }) }
"@ | Set-Content "$Work\LuaUI\overkill_air_config.lua"

$script = (Get-Content -Raw "$PSScriptRoot\overkill_air_startscript.txt") -replace 'HostPort=\d+', "HostPort=$Port"
if ($Sight -eq 'all') {
	$script = $script -replace '1:cheat\|', '1:cheat|3:globallos|'
}
if ($Replay) {
	# A replay is gzip: a header, then the start script of its game.
	$reader = [System.IO.BinaryReader]::new([System.IO.Compression.GZipStream]::new([System.IO.File]::OpenRead($Replay), [System.IO.Compression.CompressionMode]::Decompress))
	$header = $reader.ReadBytes(352)
	[void]$reader.ReadBytes([BitConverter]::ToInt32($header, 20) - 352)
	$played = [System.Text.Encoding]::UTF8.GetString($reader.ReadBytes([BitConverter]::ToInt32($header, 304)))
	$reader.Dispose()
	$options = [regex]::Match($played, '(?is)\[modoptions\]\s*\{([^{}]*)\}').Groups[1].Value
	$options = [regex]::Replace($options, '(?im)^\s*(debugcommands|deathmode)=[^;]*;\s*', '')
	$script = [regex]::Replace($script, '(?s)\[MODOPTIONS\]\s*\{', { param($found) $found.Value + "`n" + $options })
}
$script | Set-Content "$Work\script.txt"

$process = Start-Process -FilePath "$Engine\spring-headless.exe" -PassThru -NoNewWindow `
	-RedirectStandardOutput "$Work\stdout.txt" -RedirectStandardError "$Work\stderr.txt" `
	-ArgumentList '--isolation', '--write-dir', "`"$Work`"", "`"$Work\script.txt`""
$process.PriorityClass = $Priority
$process.WaitForExit()

$lines = Select-String -Path "$Work\infolog.txt" -Pattern 'OVERKILL_AIR' | ForEach-Object { $_.Line -replace '^.*OVERKILL_AIR ', '' }
$lines
# Team 0 is the one the widget directs. A battle that ran out of time with planes on both sides is a draw.
$won = 0; $lost = 0; $fought = 0; $shots = 0
foreach ($line in $lines) {
	if ($line -match 'planes0=(\d+) planes1=(\d+) .*shots0=(\d+) shots1=(\d+)') {
		$fought++
		$shots += [int]$Matches[3] + [int]$Matches[4]
		if ([int]$Matches[2] -eq 0 -and [int]$Matches[1] -gt 0) { $won++ }
		if ([int]$Matches[1] -eq 0 -and [int]$Matches[2] -gt 0) { $lost++ }
	}
}
if ($fought -gt 0) {
	"SUMMARY mode=$Mode sight=$Sight unit=$Unit x$Count enemy=$Enemy x$EnemyCount battles=$fought team0 won=$won lost=$lost drew=$($fought - $won - $lost) score=$([math]::Round(100 * ($won + ($fought - $won - $lost) / 2) / $fought))% shots per battle=$([math]::Round($shots / $fought))"
}
