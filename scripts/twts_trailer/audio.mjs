// The trailer's sound, synthesized: an original synthwave track at 120 BPM, the narrator (SAPI
// wavs from tts.ps1, pitched down and roboticized) and sound effects. Writes build/audio.wav
// and build/voice.json (when each line is heard, for the captions).
import { readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { ROOT } from './cdp.mjs'
import { CUES, DURATION, VOICE } from './timeline.mjs'

const SR = 44100
const LEN = Math.ceil(DURATION * SR)
const BEAT = 0.5
const BAR = 2

const bus = () => [new Float32Array(LEN), new Float32Array(LEN)]
const drums = bus(), bass = bus(), pads = bus(), arps = bus(), lead = bus(), fx = bus(), vox = bus()

let seed = 1234567
const random = () => {
	seed = (seed + 0x6d2b79f5) | 0
	let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
	t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
	return ((t ^ (t >>> 14)) >>> 0) / 4294967296
}
const noise = () => random() * 2 - 1
const hz = (midi) => 440 * 2 ** ((midi - 69) / 12)
const clamp01 = (x) => Math.max(0, Math.min(1, x))

/** Mixes mono samples into a bus at `t` seconds, panned -1..1. */
function mix(target, t, samples, gain = 1, pan = 0) {
	const start = Math.round(t * SR)
	const left = gain * Math.cos((pan + 1) * Math.PI / 4), right = gain * Math.sin((pan + 1) * Math.PI / 4)
	for (let i = 0; i < samples.length; i++) {
		const at = start + i
		if (at < 0 || at >= LEN) continue
		target[0][at] += samples[i] * left
		target[1][at] += samples[i] * right
	}
}

/** A state-variable low-pass/band-pass that stays stable at any cutoff (trapezoidal integration). */
class Filter {
	constructor() {
		this.a = 0
		this.b = 0
	}

	/** @returns {[number, number]} low, band */
	run(x, cutoff, q) {
		const g = Math.tan(Math.PI * Math.min(cutoff, 16000) / SR), k = 1 / q
		const a1 = 1 / (1 + g * (g + k)), a2 = g * a1
		const v3 = x - this.b
		const band = a1 * this.a + a2 * v3
		const low = this.b + a2 * this.a + g * a2 * v3
		this.a = 2 * band - this.a
		this.b = 2 * low - this.b
		this.low = low
		this.band = band
		return low
	}
}

function polyblep(phase, dt) {
	if (phase < dt) {
		const x = phase / dt
		return x + x - x * x - 1
	}
	if (phase > 1 - dt) {
		const x = (phase - 1) / dt
		return x * x + x + x + 1
	}
	return 0
}

/**
 * A subtractive synth note: detuned saws (or squares) through a resonant low-pass whose cutoff
 * follows an envelope, with attack and release.
 */
function synth({ freq, dur, wave = 'saw', voices = 1, detune = 0, attack = 0.005, release = 0.08, cutoff = 2000,
	cutoffEnd, envAmount = 0, envDecay = 0.2, q = 0.8, vibrato = 0, vibratoRate = 5.5, glideFrom, glideTime = 0.06, sub = 0 }) {
	const n = Math.round((dur + release) * SR)
	const out = new Float32Array(n)
	const phases = Array.from({ length: voices }, () => random())
	const tunes = Array.from({ length: voices }, (_, v) => 2 ** ((voices === 1 ? 0 : (v / (voices - 1) - 0.5) * 2 * detune) / 12))
	const filter = new Filter()
	let subPhase = 0
	for (let i = 0; i < n; i++) {
		const t = i / SR
		let f = freq
		if (glideFrom) f = glideFrom + (freq - glideFrom) * clamp01(t / glideTime)
		if (vibrato) f *= 1 + vibrato * Math.sin(2 * Math.PI * vibratoRate * t) * clamp01((t - 0.15) / 0.2)
		let s = 0
		for (let v = 0; v < voices; v++) {
			const dt = (f * tunes[v]) / SR
			phases[v] = (phases[v] + dt) % 1
			if (wave === 'saw') s += 2 * phases[v] - 1 - polyblep(phases[v], dt)
			else s += (phases[v] < 0.5 ? 1 : -1) + polyblep(phases[v], dt) - polyblep((phases[v] + 0.5) % 1, dt)
		}
		s /= Math.sqrt(voices)
		if (sub) {
			subPhase = (subPhase + f / 2 / SR) % 1
			s += sub * (subPhase < 0.5 ? 1 : -1)
		}
		const sweep = cutoffEnd === undefined ? cutoff : cutoff + (cutoffEnd - cutoff) * clamp01(t / dur)
		const low = filter.run(s, sweep + envAmount * Math.exp(-t / envDecay), q)
		const amp = Math.min(t / attack, 1) * (t > dur ? Math.max(0, 1 - (t - dur) / release) : 1)
		out[i] = low * amp
	}
	return out
}

function kick(gain = 1) {
	const n = Math.round(0.42 * SR), out = new Float32Array(n)
	let phase = 0
	for (let i = 0; i < n; i++) {
		const t = i / SR
		phase += 2 * Math.PI * (44 + 120 * Math.exp(-t / 0.03)) / SR
		out[i] = gain * (Math.sin(phase) * Math.exp(-t / 0.17) + (t < 0.004 ? noise() * 0.4 : 0))
	}
	return out
}

function snare(gain = 1) {
	const n = Math.round(0.32 * SR), out = new Float32Array(n)
	const filter = new Filter()
	for (let i = 0; i < n; i++) {
		const t = i / SR
		filter.run(noise(), 2100, 0.6)
		const band = filter.band
		// The 80s gate: a held noise tail that stops dead.
		const tail = t < 0.2 ? 0.28 : 0.28 * Math.max(0, 1 - (t - 0.2) / 0.02)
		out[i] = gain * (band * (Math.exp(-t / 0.09) + tail) + 0.5 * Math.sin(2 * Math.PI * 185 * t) * Math.exp(-t / 0.05))
	}
	return out
}

function hat(decay = 0.03, gain = 1) {
	const n = Math.round(decay * 6 * SR), out = new Float32Array(n)
	let a = 0, b = 0
	for (let i = 0; i < n; i++) {
		const x = noise()
		const high = x - a
		a = x
		const higher = high - b
		b = high
		out[i] = gain * 0.5 * higher * Math.exp(-(i / SR) / decay)
	}
	return out
}

function crash(gain = 1) {
	const n = Math.round(2.2 * SR), out = new Float32Array(n)
	let a = 0
	for (let i = 0; i < n; i++) {
		const t = i / SR, x = noise()
		const high = x - a
		a = x
		out[i] = gain * 0.6 * high * (Math.exp(-t / 0.5) + 0.25 * Math.exp(-t / 1.4))
	}
	return out
}

/** A sub drop with a burst of low noise: the trailer's hits. */
function impact(gain = 1, length = 1.8) {
	const n = Math.round(length * SR), out = new Float32Array(n)
	let phase = 0, low = 0
	for (let i = 0; i < n; i++) {
		const t = i / SR
		phase += 2 * Math.PI * (32 + 70 * Math.exp(-t / 0.12)) / SR
		low += 0.06 * (noise() - low)
		out[i] = gain * Math.tanh(1.8 * (Math.sin(phase) * Math.exp(-t / (length * 0.3)) + low * 3 * Math.exp(-t / 0.25)))
	}
	return out
}

/** The trailer horn: a stack of detuned saws, driven. */
function braam(midi, dur, gain = 1) {
	const voices = [0, 12, 19, 24].map((interval) => synth({
		freq: hz(midi + interval), dur, voices: 5, detune: 0.35, attack: 0.03, release: 0.9, cutoff: 500, envAmount: 2600, envDecay: 0.9, q: 0.9,
	}))
	const out = new Float32Array(voices[0].length)
	for (let i = 0; i < out.length; i++) {
		out[i] = gain * Math.tanh(1.5 * (voices[0][i] + 0.8 * voices[1][i] + 0.5 * voices[2][i] + 0.35 * voices[3][i]))
	}
	return out
}

/** Filtered noise swept between two frequencies: whooshes and risers. */
function sweep(from, to, dur, gain = 1, q = 1.2, shape = (x) => Math.sin(Math.PI * x)) {
	const n = Math.round(dur * SR), out = new Float32Array(n)
	const filter = new Filter()
	for (let i = 0; i < n; i++) {
		const x = i / n
		filter.run(noise(), from * (to / from) ** x, q)
		out[i] = gain * filter.band * shape(x)
	}
	return out
}

function chirp(from, to, dur, gain = 1) {
	const n = Math.round(dur * SR), out = new Float32Array(n)
	let phase = 0
	for (let i = 0; i < n; i++) {
		const x = i / n
		phase += 2 * Math.PI * (from * (to / from) ** x) / SR
		out[i] = gain * Math.sin(phase) * Math.sin(Math.PI * x) ** 0.5
	}
	return out
}

function bell(midi, dur, gain = 1) {
	const n = Math.round(dur * SR), out = new Float32Array(n)
	const partials = [[1, 1, 1], [2.0, 0.6, 0.8], [2.76, 0.45, 0.6], [5.4, 0.25, 0.35], [8.93, 0.12, 0.2]]
	for (let i = 0; i < n; i++) {
		const t = i / SR
		let s = 0
		for (const [ratio, amp, life] of partials) s += amp * Math.sin(2 * Math.PI * hz(midi) * ratio * t) * Math.exp(-t / (dur * 0.35 * life))
		out[i] = gain * s * 0.4
	}
	return out
}

function click(gain = 1) {
	const n = Math.round(0.03 * SR), out = new Float32Array(n)
	for (let i = 0; i < n; i++) out[i] = gain * (Math.sin(2 * Math.PI * 2400 * i / SR) + 0.5 * noise()) * Math.exp(-(i / SR) / 0.004)
	return out
}

//--------------------------------------------------------------------------------
// The music
//--------------------------------------------------------------------------------

// Am, F, C, G: root (bass) and three chord tones, as MIDI notes.
const CHORDS = [[45, 57, 60, 64], [41, 53, 57, 60], [48, 55, 60, 64], [43, 55, 59, 62]]
const kicks = []

function groove(from, to, { arp = false, hatGain = 1 } = {}) {
	for (let t = from; t < to - 1e-6; t += BAR) {
		const [root, ...tones] = CHORDS[Math.round((t - 16) / BAR) % 4]
		for (let beat = 0; beat < 4; beat++) {
			const at = t + beat * BEAT
			mix(drums, at, kick(0.62))
			kicks.push(at)
			if (beat % 2 === 1) mix(drums, at, snare(0.62))
			for (let sixteenth = 0; sixteenth < 4; sixteenth++) {
				const offbeat = sixteenth === 2
				mix(drums, at + sixteenth * BEAT / 4, hat(offbeat ? 0.05 : 0.02, hatGain * (offbeat ? 0.52 : 0.25)), 1, 0.25)
			}
		}
		mix(drums, t + 3.5 * BEAT, hat(0.16, 0.36 * hatGain), 1, -0.2)
		// Bass: eighths that jump the octave.
		const line = [0, 0, 12, 0, 0, 12, 0, 7]
		line.forEach((interval, step) => {
			mix(bass, t + step * BEAT / 2, synth({ freq: hz(root - 12 + interval), dur: 0.17, voices: 2, detune: 0.08, cutoff: 300, envAmount: 1900, envDecay: 0.09, release: 0.05, sub: 0.3 }), 0.34)
		})
		tones.forEach((tone, k) => {
			mix(pads, t, synth({ freq: hz(tone), dur: BAR - 0.05, voices: 5, detune: 0.22, attack: 0.08, release: 0.3, cutoff: 2800, q: 0.7 }), 0.28, (k - 1) * 0.5)
		})
		if (arp) {
			for (let step = 0; step < 16; step++) {
				const tone = tones[step % 3] + 12 * (Math.floor(step / 3) % 2) + 12
				mix(arps, t + step * BEAT / 4, synth({ freq: hz(tone), dur: 0.09, cutoff: 500, envAmount: 4200, envDecay: 0.07, release: 0.12, q: 1.4 }), 0.27, step % 2 ? 0.5 : -0.5)
			}
		}
	}
}

/** A melody as [beat, length in beats, MIDI note] from `start`. */
function melody(start, notes, gain = 0.38, transpose = 0) {
	let previous
	for (const [beat, length, note] of notes) {
		const freq = hz(note + transpose)
		mix(lead, start + beat * BEAT, synth({
			freq, dur: length * BEAT - 0.03, voices: 3, detune: 0.14, attack: 0.012, release: 0.14, cutoff: 3800, envAmount: 3000,
			envDecay: 0.25, q: 1.1, vibrato: 0.006, glideFrom: previous, sub: 0.25,
		}), gain)
		previous = freq
	}
}

const PHRASE_A = [[0, 1.5, 76], [1.5, 0.5, 74], [2, 1, 72], [3, 1, 69], [4, 1.5, 72], [5.5, 0.5, 74], [6, 1, 76], [7, 1, 77],
	[8, 1.5, 79], [9.5, 0.5, 76], [10, 1, 72], [11, 1, 76], [12, 2, 74], [14, 1, 71], [15, 1, 74]]
const PHRASE_B = [[0, 1, 81], [1, 0.5, 79], [1.5, 1.5, 76], [3, 1, 72], [4, 1, 77], [5, 0.5, 76], [5.5, 1.5, 72], [7, 1, 69],
	[8, 1, 76], [9, 1, 79], [10, 1.5, 84], [11.5, 0.5, 83], [12, 1, 83], [13, 1, 79], [14, 2, 74]]

// Cold open: a drone that slowly opens, and heartbeats.
for (const [note, pan] of [[33, 0], [45, -0.4], [52, 0.4]]) {
	mix(pads, 0.3, synth({ freq: hz(note), dur: 7.5, voices: 5, detune: 0.2, attack: 2.5, release: 0.4, cutoff: 180, cutoffEnd: 900, q: 1 }), 0.3, pan)
}
for (const t of [5, 6, 7]) {
	mix(drums, t, kick(0.5))
	mix(drums, t + 0.22, kick(0.3))
}

// Build: an arpeggio whose filter opens, kicks growing, a snare roll, a riser, then a breath.
for (let step = 0; step < 60; step++) {
	const t = 8 + step * BEAT / 4
	const tone = [57, 60, 64, 69, 72, 69, 64, 60][step % 8]
	mix(arps, t, synth({ freq: hz(tone), dur: 0.09, cutoff: 350 + 70 * step, envAmount: 1200 + 60 * step, envDecay: 0.07, release: 0.12, q: 1.4 }), 0.24, step % 2 ? 0.5 : -0.5)
}
for (let t = 8; t < 15.4; t += BEAT) {
	mix(drums, t, kick(0.45 + 0.06 * (t - 8)))
	kicks.push(t)
}
for (let t = 12, gap = BEAT / 2; t < 15.45; t += gap) {
	if (t >= 14) gap = BEAT / 4
	if (t >= 15) gap = BEAT / 8
	mix(drums, t, snare(0.16 + 0.07 * (t - 12)))
}
mix(fx, 11.5, sweep(300, 7000, 4, 0.5, 1.5, (x) => x * x), 1)
mix(fx, 12, synth({ freq: hz(81), glideFrom: hz(57), glideTime: 3.4, dur: 3.45, voices: 3, detune: 0.3, attack: 1.5, release: 0.02, cutoff: 3000 }), 0.14)

// The drop and the main groove.
mix(fx, CUES.drop, impact(1.3, 2.4))
mix(fx, CUES.drop, braam(33, 1.9, 0.55))
mix(drums, CUES.drop, crash(0.5))
groove(16, 24)
groove(24, 32, { arp: true })
groove(32, 38.5, { arp: true })
melody(16, PHRASE_A)
melody(28, PHRASE_B, 0.34)

// The table: the music holds its breath, then the sad trombone, then a fill.
const TROMBONE = [[39, 0.38, 62], [39.45, 0.38, 61], [39.9, 0.38, 60], [40.35, 1.25, 59]]
TROMBONE.forEach(([t, dur, note], k) => {
	mix(lead, t, synth({
		freq: hz(note - 12), glideFrom: hz(note - 12 + 0.7), glideTime: 0.3, dur, voices: 2, detune: 0.07, attack: 0.04, release: 0.12,
		cutoff: 500, envAmount: 1300, envDecay: 0.25, q: 2.2, vibrato: k === 3 ? 0.02 : 0, vibratoRate: 5,
	}), 0.55)
})
for (let k = 0; k < 6; k++) mix(drums, 41.25 + k * BEAT / 4, snare(0.25 + 0.06 * k))
// Gary's sparkle.
;[81, 84, 88, 93, 96].forEach((note, k) => mix(arps, CUES.sparkle + k * 0.06, bell(note, 0.6, 0.35), 1, k % 2 ? 0.6 : -0.6))

// The funeral for RmlUi: a bell over a drone and a slow heartbeat.
mix(fx, CUES.bell, bell(45, 2.4, 0.9))
mix(pads, 42, synth({ freq: hz(33), dur: 3.7, voices: 5, detune: 0.2, attack: 0.5, release: 0.05, cutoff: 300, cutoffEnd: 900, q: 1 }), 0.4)
for (const t of [42, 43]) mix(drums, t, kick(0.6))
// The build to the hottest tech: kicks, a quickening snare roll and a riser, a breath, then the second drop.
for (let t = 44; t < 45.7; t += BEAT) {
	mix(drums, t, kick(0.5 + 0.1 * (t - 44)))
	kicks.push(t)
}
for (let t = 44, gap = BEAT / 2; t < 45.72; t += gap) {
	if (t >= 45) gap = BEAT / 4
	if (t >= 45.5) gap = BEAT / 8
	mix(drums, t, snare(0.16 + 0.14 * (t - 44)))
}
mix(fx, 44, sweep(400, 8000, 1.75, 0.5, 1.5, (x) => x * x))
mix(fx, 44, synth({ freq: hz(81), glideFrom: hz(57), glideTime: 1.7, dur: 1.72, voices: 3, detune: 0.3, attack: 0.8, release: 0.02, cutoff: 3000 }), 0.14)
mix(fx, CUES.drop2, impact(1.1, 2))
mix(fx, CUES.drop2, braam(33, 1.5, 0.4))
mix(drums, CUES.drop2, crash(0.45))
groove(46, 54, { arp: true })
melody(46, PHRASE_A, 0.33, 12)

// The last hit and the ride out.
mix(fx, CUES.finalHit, impact(1.3, 2.6))
mix(fx, CUES.finalHit, braam(33, 2.4, 0.5))
mix(drums, CUES.finalHit, crash(0.55))
;[57, 60, 64, 69].forEach((tone, k) => {
	mix(pads, 54, synth({ freq: hz(tone), dur: 4.5, voices: 5, detune: 0.22, attack: 0.05, release: 1.4, cutoff: 1800, cutoffEnd: 500, q: 0.7 }), 0.2, (k - 1.5) * 0.4)
})
;[81, 76, 72, 69, 64, 60, 57].forEach((tone, k) => {
	mix(arps, 54.5 + k * BEAT, synth({ freq: hz(tone), dur: 0.2, cutoff: 600, envAmount: 3500, envDecay: 0.12, release: 0.3, q: 1.4 }), 0.26 * (1 - k * 0.09), k % 2 ? 0.5 : -0.5)
})

// Sound effects on the picture's cues.
mix(fx, CUES.studioHit, impact(0.9, 1.6))
mix(fx, CUES.liesSlam, impact(1.1, 2))
mix(fx, CUES.liesSlam - 0.35, sweep(200, 3000, 0.4, 0.35))
mix(fx, CUES.chatPop, chirp(700, 1100, 0.09, 0.3))
mix(fx, 5, sweep(2500, 300, 0.5, 0.3))
mix(fx, 8, sweep(300, 2500, 0.5, 0.3))
CUES.enhance.forEach((t, k) => {
	mix(fx, t, chirp(500 + 200 * k, 1500 + 500 * k, 0.14, 0.32))
	mix(fx, t + 0.12, sweep(600, 4000 + 1000 * k, 0.45, 0.3))
})
CUES.titleWords.slice(1).forEach((t) => mix(fx, t, impact(0.55, 0.8)))
mix(fx, CUES.stamp, impact(0.7, 0.9))
for (const t of [20, 24, 28, 32, 36]) mix(fx, t - 0.2, sweep(400, 5000, 0.45, 0.3), 1, t % 8 ? -0.5 : 0.5)
for (const t of CUES.modeClicks) {
	mix(fx, t, click(0.6))
	mix(fx, t, impact(0.3, 0.5))
}
for (let t = 28.6; t < 31.6; t += 0.37) mix(fx, t, click(0.22), 1, noise() * 0.5)
mix(fx, CUES.viewClick - 0.4, click(0.6))
mix(fx, CUES.disabled, impact(0.9, 1.1))
mix(fx, CUES.disabled, click(0.9))
for (const t of CUES.hypeWords) mix(fx, t, impact(0.5, 0.7))
mix(fx, CUES.year, impact(0.6, 0.8))
mix(fx, CUES.newBurst, chirp(900, 1600, 0.09, 0.3))
mix(fx, CUES.sticker, impact(0.6, 0.9))
mix(fx, CUES.sticker, click(0.9))
CUES.reviewCards.forEach((t, k) => {
	mix(fx, t - 0.25, sweep(500, 5000, 0.35, 0.3), 1, k % 2 ? 0.5 : -0.5)
	mix(fx, t, impact(0.4, 0.6))
})
mix(fx, CUES.outNow, impact(0.5, 0.7))

//--------------------------------------------------------------------------------
// The narrator
//--------------------------------------------------------------------------------

async function loadWav(file) {
	const data = await readFile(file)
	let at = 12
	while (data.toString('ascii', at, at + 4) !== 'data') at += 8 + data.readUInt32LE(at + 4)
	const count = data.readUInt32LE(at + 4) / 2
	const samples = new Float32Array(count)
	for (let i = 0; i < count; i++) samples[i] = data.readInt16LE(at + 8 + i * 2) / 32768
	return samples
}

/**
 * Trimmed, pitched down by resampling, then given a metallic edge. The drive leaves a constant
 * offset, which the reverb would multiply, so a 30 Hz high-pass ends the chain.
 */
function robot(samples) {
	let first = 0, last = samples.length - 1
	while (first < last && Math.abs(samples[first]) < 0.02) first++
	while (last > first && Math.abs(samples[last]) < 0.02) last--
	const speed = 0.88
	const n = Math.floor((last - first) / speed)
	const out = new Float32Array(n + Math.round(0.05 * SR))
	const comb = new Float32Array(Math.round(0.0062 * SR))
	const keep = 1 - 2 * Math.PI * 30 / SR
	let driven = 0, previous = 0
	for (let i = 0; i < out.length; i++) {
		const position = first + i * speed, index = Math.floor(position), frac = position - index
		const dry = i < n ? (samples[index] ?? 0) * (1 - frac) + (samples[index + 1] ?? 0) * frac : 0
		const ring = dry * Math.sin(2 * Math.PI * 62 * i / SR)
		const slot = i % comb.length
		const echoed = dry + 0.55 * comb[slot]
		comb[slot] = echoed
		previous = driven
		driven = Math.tanh(2.2 * (0.6 * dry + 0.3 * ring + 0.32 * echoed))
		out[i] = driven - previous + keep * (out[i - 1] ?? 0)
	}
	return out
}

const heard = []
for (const { id, t, caption } of VOICE) {
	const samples = robot(await loadWav(join(ROOT, 'build', 'tts', `${id}.wav`)))
	mix(vox, t, samples, 0.95)
	heard.push({ id, t, end: Number((t + samples.length / SR).toFixed(2)), caption })
}
heard.forEach((line, k) => {
	const next = heard[k + 1]
	const clash = next && next.t < line.end - 0.25 ? '  << runs into ' + next.id : ''
	console.log(`${line.id.padEnd(9)} ${line.t.toFixed(2).padStart(6)} -> ${line.end.toFixed(2).padStart(6)}${clash}`)
})
await writeFile(join(ROOT, 'build', 'voice.json'), JSON.stringify(heard, null, '\t'))

//--------------------------------------------------------------------------------
// Mixdown
//--------------------------------------------------------------------------------

// The kick pumps the bass, pads and arpeggios.
const pump = new Float32Array(LEN).fill(1)
for (const t of kicks) {
	const start = Math.round(t * SR)
	for (let i = 0; i < 0.3 * SR && start + i < LEN; i++) {
		pump[start + i] = Math.min(pump[start + i], 1 - 0.7 * Math.exp(-(i / SR) / 0.09))
	}
}

/** A ping-pong echo, a dotted eighth apart. */
function echo(source, gain, feedback = 0.42) {
	const delay = Math.round(0.375 * SR)
	const out = bus()
	for (let i = delay; i < LEN; i++) {
		out[0][i] = gain * source[1][i - delay] + feedback * out[1][i - delay]
		out[1][i] = gain * source[0][i - delay] + feedback * out[0][i - delay]
	}
	return out
}

/** A Schroeder reverb: damped combs into allpasses, a little wider on the right. */
function reverb(source, gain, size = 1) {
	const out = bus()
	const combs = [1557, 1617, 1491, 1422, 1277, 1356, 1188, 1116], allpasses = [556, 441, 341, 225]
	for (let channel = 0; channel < 2; channel++) {
		const input = source[channel], wet = out[channel]
		for (const length of combs) {
			const line = new Float32Array(Math.round((length + channel * 23) * size))
			let damp = 0
			for (let i = 0; i < LEN; i++) {
				const slot = i % line.length, y = line[slot]
				damp = y * 0.75 + damp * 0.25
				line[slot] = input[i] + damp * 0.84
				wet[i] += y
			}
		}
		for (const length of allpasses) {
			const line = new Float32Array(length + channel * 23)
			for (let i = 0; i < LEN; i++) {
				const slot = i % line.length, y = line[slot]
				line[slot] = wet[i] + y * 0.5
				wet[i] = y - wet[i] * 0.5
			}
		}
		for (let i = 0; i < LEN; i++) wet[i] *= gain * 0.12
	}
	return out
}

const leadEcho = echo(lead, 0.3), arpEcho = echo(arps, 0.3)
const send = bus()
for (let c = 0; c < 2; c++) {
	for (let i = 0; i < LEN; i++) {
		send[c][i] = 0.35 * lead[c][i] + 0.25 * arps[c][i] * pump[i] + 0.3 * pads[c][i] * pump[i] + 0.15 * drums[c][i] + 0.55 * fx[c][i] + 0.5 * vox[c][i]
	}
}
const hall = reverb(send, 1, 1.25)

// The music ducks under the narrator, and closes its filter into the table's punchline.
const duck = new Float32Array(LEN)
let follow = 0
for (let i = 0; i < LEN; i++) {
	const level = Math.abs(vox[0][i])
	follow = level > follow ? follow + (level - follow) * 0.01 : follow * 0.99997
	duck[i] = 1 - 0.8 * Math.min(1, follow * 5)
}
const master = bus()
for (let c = 0; c < 2; c++) {
	const filter = new Filter()
	let dull = 0
	for (let i = 0; i < LEN; i++) {
		const t = i / SR
		let music = 0.8 * drums[c][i] + (0.95 * bass[c][i] + pads[c][i] + arps[c][i] + arpEcho[c][i]) * pump[i] + lead[c][i] + leadEcho[c][i]
		if (t >= 36.5 && t < 39) music = filter.run(music, 16000 * 0.02 ** clamp01((t - 36.5) / 2), 0.9)
		// A treble lift: the synths alone come out dull.
		dull += 0.3 * (music - dull)
		music += 0.9 * (music - dull)
		master[c][i] = Math.tanh(0.72 * (music * duck[i] + 0.75 * fx[c][i] * (0.25 + 0.75 * duck[i]) + hall[c][i] + 1.7 * vox[c][i]))
	}
}

// How far each line of the narrator stands above the music under it.
for (const line of heard) {
	let voice = 0, bed = 0
	for (let i = Math.round(line.t * SR); i < Math.round(line.end * SR); i++) {
		const music = 0.8 * drums[0][i] + (0.95 * bass[0][i] + pads[0][i] + arps[0][i]) * pump[i] + lead[0][i]
		voice += (1.7 * vox[0][i]) ** 2
		bed += (music * duck[i] + 0.75 * fx[0][i] * (0.25 + 0.75 * duck[i])) ** 2
	}
	line.over = Number((10 * Math.log10(voice / Math.max(bed, 1e-9))).toFixed(1))
}
console.log('voice over music, dB:', heard.map((line) => `${line.id} ${line.over}`).join(', '))

let peak = 0
for (let c = 0; c < 2; c++) for (let i = 0; i < LEN; i++) peak = Math.max(peak, Math.abs(master[c][i]))
const wav = Buffer.alloc(44 + LEN * 4)
wav.write('RIFF', 0)
wav.writeUInt32LE(36 + LEN * 4, 4)
wav.write('WAVEfmt ', 8)
wav.writeUInt32LE(16, 16)
wav.writeUInt16LE(1, 20)
wav.writeUInt16LE(2, 22)
wav.writeUInt32LE(SR, 24)
wav.writeUInt32LE(SR * 4, 28)
wav.writeUInt16LE(4, 32)
wav.writeUInt16LE(16, 34)
wav.write('data', 36)
wav.writeUInt32LE(LEN * 4, 40)
// Fade the very end.
for (let i = 0; i < LEN; i++) {
	const fade = Math.min(1, (LEN - i) / (0.3 * SR))
	for (let c = 0; c < 2; c++) wav.writeInt16LE(Math.round(master[c][i] / peak * 0.94 * fade * 32767), 44 + i * 4 + c * 2)
}
await writeFile(join(ROOT, 'build', 'audio.wav'), wav)
console.log(`wrote build/audio.wav (${(LEN / SR).toFixed(1)} s, peak ${peak.toFixed(2)})`)
