# The narrator's lines as 44.1 kHz mono wav files, from a Windows SAPI voice. audio.mjs pitches
# them down and adds the robot.
param([string]$OutDir = "$PSScriptRoot\build\tts")

Add-Type -AssemblyName System.Speech
New-Item -ItemType Directory -Force $OutDir | Out-Null

$lines = [ordered]@{
	world    = "In a world <break time='380ms'/> where raw totals lie."
	carried  = "One man <break time='220ms'/> says he carried."
	eat      = "But late game numbers <break time='160ms'/> eat everything."
	enhance1 = "Enhance."
	enhance2 = "Enhance."
	enhance3 = "<prosody pitch='+12%'>Enhance!</prosody>"
	there    = "Your whole early game."
	time     = "Time."
	weighted = "Weighted."
	team     = "Team."
	stats    = "Stats."
	era      = "Every window, <break time='120ms'/> judged against its own era."
	live     = "Live. <break time='200ms'/> Every second."
	hover    = "Hover a band. <break time='160ms'/> Dim the rest."
	modes    = "Three graph modes."
	table    = "And the table <break time='220ms'/> tells the truth."
	sorry    = "Sorry, <break time='120ms'/> Larry."
	old      = "The old one got disabled."
	hot      = "<prosody rate='+25%'>Rebuilt with the hottest graphics tech,</prosody>"
	year     = "of nineteen ninety-two."
	sticker  = "Open G L compatible."
	outtitle = "Time Weighted Team Stats."
	outnow   = "Out now!"
}

$format = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(44100, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono)
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
$synth.SelectVoice('Microsoft David Desktop')
foreach ($name in $lines.Keys) {
	$synth.SetOutputToWaveFile((Join-Path $OutDir "$name.wav"), $format)
	$ssml = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'><prosody rate='-12%'>$($lines[$name])</prosody></speak>"
	$synth.SpeakSsml($ssml)
}
$synth.SetOutputToNull()
$synth.Dispose()
Get-ChildItem $OutDir -Filter *.wav | ForEach-Object { '{0,-10} {1,6:N2} s' -f $_.BaseName, (($_.Length - 46) / 88200) }
