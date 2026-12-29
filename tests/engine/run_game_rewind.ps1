# Plays a replay in the real engine with the Game Rewind widget and prints what recording costs,
# how far the rewound picture is from the game, and (with graphics) saves pictures of the rewind.
# Usage: pwsh tests/engine/run_game_rewind.ps1 [-Replay file.sdfz] [-Seconds 600] [-Headless] [-Force] [-Quiet]
# With graphics a small game window opens for about two minutes. The engine writes into a folder of
# its own and only reads the game package, the map and the engine from the installed client.
# -Quiet is for a run next to a game that is played: the window is put beside the screens and is
# not made the active window, the frame rate is capped and the engine runs at low priority. Should
# the window become the active one all the same, the run is stopped at once.
param(
	[string]$Replay,
	[int]$Seconds = 600,
	[switch]$Headless,
	[switch]$Force, # run next to a game that is open
	[switch]$Quiet,
	[switch]$PlayerView, # see the replay as a player of the watched team does, not with every unit in sight
	[int]$Width = 1280,
	[int]$Height = 720,
	[int]$TimeoutSeconds = 360,
	[string]$Data = "$env:LOCALAPPDATA\modlobby\data",
	[string[]]$Maps = @("$env:LOCALAPPDATA\modlobby\data\maps", "$env:LOCALAPPDATA\Programs\Beyond-All-Reason\data\maps"),
	[string]$Engine = "$env:LOCALAPPDATA\modlobby\data\engine\2026.09.03",
	[string]$Work = "$env:TEMP\game_rewind_run"
)
$ErrorActionPreference = 'Stop'
$repo = Resolve-Path "$PSScriptRoot\..\.."
if (-not $Force -and (Get-Process spring -ErrorAction SilentlyContinue)) {
	throw 'A game is open. The run takes processor time and, with graphics, opens a window: close the game or pass -Force.'
}
if (-not $Replay) {
	$Replay = (Get-ChildItem "$Data\demos\*.sdfz" | Where-Object Length -gt 2MB | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}

# A replay is gzip: a header, then the start script of its game.
$reader = [System.IO.BinaryReader]::new([System.IO.Compression.GZipStream]::new([System.IO.File]::OpenRead($Replay), [System.IO.Compression.CompressionMode]::Decompress))
$header = $reader.ReadBytes(352)
[void]$reader.ReadBytes([BitConverter]::ToInt32($header, 20) - 352)
$played = [System.Text.Encoding]::UTF8.GetString($reader.ReadBytes([BitConverter]::ToInt32($header, 304)))
$reader.Dispose()
$game = [regex]::Match($played, '(?i)gametype=([^;]*);').Groups[1].Value
$mapName = [regex]::Match($played, '(?i)mapname=([^;]*);').Groups[1].Value
$map = ($mapName.ToLower() -replace ' ', '_') + '.sd7'

# The package of that game version: the rapid index names it.
$package = $null
foreach ($versions in Get-ChildItem "$Data\rapid\*\byar\versions.gz") {
	$lines = [System.IO.StreamReader]::new([System.IO.Compression.GZipStream]::new([System.IO.File]::OpenRead($versions.FullName), [System.IO.Compression.CompressionMode]::Decompress)).ReadToEnd() -split "`n"
	$line = $lines | Where-Object { $_.TrimEnd().EndsWith(",$game") } | Select-Object -First 1
	if ($line) { $package = ($line -split ',')[1] }
}
if (-not $package -or -not (Test-Path "$Data\packages\$package.sdp")) { throw "No local package for '$game'" }
$mapFile = $Maps | ForEach-Object { Join-Path $_ $map } | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $mapFile) { throw "No local map '$map'" }

$widget = "$Work\LuaUI\Widgets\gui_game_rewind"
New-Item -ItemType Directory -Force "$Work\packages", "$Work\maps", "$widget\include", "$Work\LuaUI\Config" | Out-Null
if (-not (Test-Path "$Work\pool")) {
	New-Item -ItemType Junction -Path "$Work\pool" -Target "$Data\pool" | Out-Null
}
Get-ChildItem "$Work\packages" -Filter *.sdp | Where-Object Name -ne "$package.sdp" | Remove-Item -Force
Get-ChildItem "$Work\maps" | Where-Object Name -ne $map | Remove-Item -Force
if (-not (Test-Path "$Work\packages\$package.sdp")) { Copy-Item "$Data\packages\$package.sdp" "$Work\packages\" }
if (-not (Test-Path "$Work\maps\$map")) { Copy-Item $mapFile "$Work\maps\" }
Get-ChildItem "$Work\LuaUI\Widgets" -Filter *.png | Remove-Item -Force
Copy-Item -Force "$repo\Widgets\gui_game_rewind\include\*.lua" "$widget\include"
$probe = "local PROBE = { seconds = $Seconds, pictures = $((-not $Headless).ToString().ToLower()), playerView = $($PlayerView.ToString().ToLower()) }`n" + (Get-Content -Raw "$PSScriptRoot\game_rewind_probe.lua")
(Get-Content -Raw "$repo\Widgets\gui_game_rewind\gui_game_rewind.lua") + "`n" + $probe | Set-Content "$widget\gui_game_rewind.lua"
Copy-Item -Force "$Data\LuaUI\Config\BYAR.lua" "$Work\LuaUI\Config\BYAR.lua"

# The player's own settings, in a window, without sound.
$own = @{
	Fullscreen = 0; WindowBorderless = 0; XResolutionWindowed = $Width; YResolutionWindowed = $Height
	WindowPosX = 40; WindowPosY = 40; WindowState = 0; snd_volmaster = 0; VSync = 0; MinimizeOnFocusLoss = 0
}
if ($Quiet) {
	Add-Type -AssemblyName System.Windows.Forms
	Add-Type -Namespace Native -Name Window -MemberDefinition @'
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr window, out uint processId);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr window);
'@
	# Right of every screen: drawn, but not seen.
	$own.WindowPosX = ([System.Windows.Forms.Screen]::AllScreens | ForEach-Object { $_.Bounds.Right } | Measure-Object -Maximum).Maximum + 200
	$own.WindowPosY = 100
	$own.VSync = 1
	$env:SDL_WINDOW_NO_ACTIVATION_WHEN_SHOWN = '1' # SDL 2.0.18: show the window without making it the active one
}
$settings = Get-Content "$Data\springsettings.cfg" | Where-Object { -not $own.ContainsKey(($_ -split '=')[0].Trim()) }
$settings + ($own.GetEnumerator() | ForEach-Object { "$($_.Key) = $($_.Value)" }) | Set-Content "$Work\springsettings.cfg"

Remove-Item -Force "$Work\infolog.txt" -ErrorAction SilentlyContinue
$exe = if ($Headless) { 'spring-headless.exe' } else { 'spring.exe' }
$process = Start-Process -FilePath "$Engine\$exe" -PassThru -NoNewWindow:$Headless `
	-RedirectStandardOutput "$Work\stdout.txt" -RedirectStandardError "$Work\stderr.txt" `
	-ArgumentList '--isolation', '--write-dir', "`"$Work`"", '--config', "`"$Work\springsettings.cfg`"", "`"$Replay`""
if ($Quiet) { $process.PriorityClass = 'BelowNormal' }
$before = if ($Quiet) { [Native.Window]::GetForegroundWindow() } else { [IntPtr]::Zero }

# The probe quits the engine when it is done. A widget that did not load or was removed never does.
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$checked = Get-Date
while (-not $process.WaitForExit(250)) {
	if ($Quiet) {
		$owner = 0
		$front = [Native.Window]::GetForegroundWindow()
		[void][Native.Window]::GetWindowThreadProcessId($front, [ref]$owner)
		if ($owner -eq $process.Id) {
			$process.Kill()
			[void][Native.Window]::SetForegroundWindow($before)
			'STOPPED: the test window became the active window'
			break
		}
		if ($front -ne [IntPtr]::Zero) { $before = $front }
	}
	if (((Get-Date) - $checked).TotalSeconds -lt 5) { continue }
	$checked = Get-Date
	$failed = (Test-Path "$Work\infolog.txt") -and (Select-String -Path "$Work\infolog.txt" -Pattern 'Failed to load: gui_game_rewind|Removed widget: Game Rewind|Removed:\s+LuaUI/Widgets/gui_game_rewind' -Quiet)
	if ($failed -or (Get-Date) -gt $deadline) {
		$process.Kill()
		if ($failed) { 'STOPPED: the widget did not load or was removed' } else { 'TIMEOUT: the engine was stopped' }
		break
	}
}

"replay: $(Split-Path -Leaf $Replay)  ($game, $mapName)"
Select-String -Path "$Work\infolog.txt" -Pattern 'GAME_REWIND' | ForEach-Object { $_.Line -replace '^.*GAME_REWIND, ', '' }
Select-String -Path "$Work\infolog.txt" -Pattern 'Game Rewind|gui_game_rewind|Removed widget|Sandbox error' | Where-Object { $_.Line -notmatch 'GAME_REWIND|Loading widget' } | Select-Object -First 30 | ForEach-Object { $_.Line }
Get-ChildItem "$Work\LuaUI\Widgets" -Filter *.png | ForEach-Object { $_.FullName }
