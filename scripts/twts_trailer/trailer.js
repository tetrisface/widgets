// The trailer's picture as a pure function of time: renderAt(t, frame) puts every element where
// it belongs at t seconds, so frames can be captured in any order. `frame` is the recorded
// widget frame for t (see timeline.widgetShot), or null.
import { CUES, FPS, POSTER, SCENES, VOICE } from './timeline.mjs'

const $ = (id) => document.getElementById(id)
const clamp = (x, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, x))
const prog = (t, from, to) => clamp((t - from) / (to - from))
const lerp = (a, b, u) => a + (b - a) * u
const outCubic = (u) => 1 - (1 - u) ** 3
const outExpo = (u) => (u >= 1 ? 1 : 1 - 2 ** (-10 * u))
const inCubic = (u) => u ** 3
const inOut = (u) => (u < 0.5 ? 4 * u ** 3 : 1 - (-2 * u + 2) ** 3 / 2)
const outBack = (u) => 1 + 2.70158 * (u - 1) ** 3 + 1.70158 * (u - 1) ** 2
// Repeatable noise in -1..1 from two numbers.
const hash = (a, b = 0) => {
	const x = Math.sin(a * 127.1 + b * 311.7) * 43758.5453
	return (x - Math.floor(x)) * 2 - 1
}
const beatPulse = (t, rate = 0.5) => Math.exp(-(((t % rate) + rate) % rate) / 0.11)

function show(id, visible, display = 'block') {
	$(id).style.display = visible ? display : 'none'
	return visible
}
function put(id, transform, opacity) {
	const node = $(id)
	node.style.transform = transform
	if (opacity !== undefined) node.style.opacity = opacity
}
/** Lands hard: from `from` times its size down to 1 at `at`. */
function slam(id, t, at, { from = 2.6, dur = 0.24, extra = '' } = {}) {
	const u = outExpo(prog(t, at, at + dur))
	put(id, `${extra} scale(${lerp(from, 1, u)})`, t < at ? 0 : prog(t, at, at + 0.05))
}

//--------------------------------------------------------------------------------
// Backdrop: an outrun sky, sun and grid
//--------------------------------------------------------------------------------

const bg = $('bg').getContext('2d')
const STARS = Array.from({ length: 110 }, (_, i) => ({ x: (hash(i, 1) + 1) * 960, y: (hash(i, 2) + 1) * 300, r: 0.8 + (hash(i, 3) + 1) * 0.9, p: hash(i, 4) * 6 }))

/** How lit the world is: nearly dark in the cold open, full after the drop, night at the grave. */
function energyAt(t) {
	if (t < 15.25) return lerp(0.1, 0.22, prog(t, 7.6, 8.4))
	if (t < 16) return 0
	if (t < 41.8) return 1
	if (t < 46) return lerp(1, 0.28, prog(t, 41.8, 42.4))
	return lerp(0.28, 1, prog(t, 46, 46.25))
}

function drawBackdrop(t) {
	const W = 1920, H = 1080, horizon = 660
	const energy = energyAt(t)
	const pulse = t >= 16 && t < 59 ? beatPulse(t) : 0
	const sky = bg.createLinearGradient(0, 0, 0, horizon)
	sky.addColorStop(0, '#05010f')
	sky.addColorStop(0.55, `rgb(${Math.round(12 + 26 * energy)},${Math.round(3 + 4 * energy)},${Math.round(28 + 50 * energy)})`)
	sky.addColorStop(1, `rgb(${Math.round(20 + 150 * energy)},${Math.round(4 + 26 * energy)},${Math.round(40 + 90 * energy)})`)
	bg.fillStyle = sky
	bg.fillRect(0, 0, W, horizon)

	for (const star of STARS) {
		bg.globalAlpha = (0.25 + 0.75 * energy) * (0.55 + 0.45 * Math.sin(t * 1.3 + star.p))
		bg.fillStyle = '#fff'
		bg.fillRect(star.x, star.y, star.r, star.r)
	}
	bg.globalAlpha = 1

	// The sun rises on the drop and sets for the funeral.
	const rise = t < 16 ? 0 : t < 42 ? outCubic(prog(t, 16, 17.3)) : t < 46 ? 1 - 0.75 * inOut(prog(t, 41.8, 42.6)) : lerp(0.25, 1, outCubic(prog(t, 46, 46.8)))
	if (rise > 0 && energy > 0) {
		const cx = 960, r = 270, cy = horizon - 130 + (1 - rise) * 420
		const halo = bg.createRadialGradient(cx, cy, r * 0.6, cx, cy, r * 2.3)
		halo.addColorStop(0, `rgba(255,60,150,${0.42 * energy + 0.12 * pulse})`)
		halo.addColorStop(1, 'rgba(255,60,150,0)')
		bg.fillStyle = halo
		bg.fillRect(0, 0, W, horizon)
		bg.save()
		bg.beginPath()
		bg.rect(0, 0, W, horizon)
		bg.clip()
		bg.beginPath()
		bg.arc(cx, cy, r, 0, Math.PI * 2)
		bg.clip()
		const sun = bg.createLinearGradient(0, cy - r, 0, cy + r)
		sun.addColorStop(0, '#fff3a0')
		sun.addColorStop(0.45, '#ffb347')
		sun.addColorStop(1, '#ff2d95')
		bg.globalAlpha = energy
		bg.fillStyle = sun
		bg.fillRect(cx - r, cy - r, r * 2, r * 2)
		// The stripes cut out of its lower half.
		bg.globalAlpha = 1
		bg.fillStyle = `rgb(${Math.round(20 + 110 * energy)},${Math.round(4 + 16 * energy)},${Math.round(40 + 80 * energy)})`
		for (let k = 0; k < 7; k++) {
			bg.fillRect(cx - r, cy + r * (0.08 + k * 0.135), r * 2, 5 + k * 4.5)
		}
		bg.restore()
	}

	const ground = bg.createLinearGradient(0, horizon, 0, H)
	ground.addColorStop(0, `rgb(${Math.round(30 + 90 * energy)},${Math.round(4 + 10 * energy)},${Math.round(50 + 70 * energy)})`)
	ground.addColorStop(0.25, '#12032c')
	ground.addColorStop(1, '#07011a')
	bg.fillStyle = ground
	bg.fillRect(0, horizon, W, H - horizon)

	const alpha = 0.14 + 0.62 * energy
	bg.strokeStyle = `rgba(255,45,149,${alpha})`
	bg.lineWidth = 2
	bg.beginPath()
	for (let i = -24; i <= 24; i++) {
		bg.moveTo(960 + i * 26, horizon)
		bg.lineTo(960 + i * 300, H)
	}
	bg.stroke()
	const phase = (t * 0.55) % 1
	for (let k = 0; k < 13; k++) {
		const p = ((k + phase) / 13) ** 2.4
		const y = horizon + (H - horizon) * p
		bg.strokeStyle = `rgba(255,45,149,${alpha * (0.25 + 0.75 * Math.min(1, p * 5))})`
		bg.lineWidth = 1 + 3.5 * p
		bg.beginPath()
		bg.moveTo(0, y)
		bg.lineTo(W, y)
		bg.stroke()
	}
	const glow = bg.createLinearGradient(0, horizon - 60, 0, horizon + 70)
	glow.addColorStop(0, 'rgba(255,45,149,0)')
	glow.addColorStop(0.46, `rgba(255,120,190,${(0.5 + 0.25 * pulse) * energy})`)
	glow.addColorStop(1, 'rgba(255,45,149,0)')
	bg.fillStyle = glow
	bg.fillRect(0, horizon - 60, W, 130)
}

//--------------------------------------------------------------------------------
// Hits: shake and flash
//--------------------------------------------------------------------------------

const HITS = [
	{ t: CUES.studioHit, shake: 5 }, { t: CUES.liesSlam, shake: 24, flash: 0.35 },
	...CUES.enhance.map((t, k) => ({ t, shake: 9 + 7 * k, flash: 0.12 + 0.08 * k })),
	{ t: CUES.drop, shake: 44, flash: 0.9 }, ...CUES.titleWords.slice(1).map((t) => ({ t, shake: 20, flash: 0.18 })),
	{ t: CUES.stamp, shake: 14 }, ...CUES.modeClicks.map((t) => ({ t, shake: 10, flash: 0.12 })),
	{ t: CUES.viewClick, shake: 26, flash: 0.4 }, { t: CUES.disabled, shake: 22, flash: 0.15 },
	...CUES.hypeWords.map((t) => ({ t, shake: 16 })), { t: CUES.drop2, shake: 36, flash: 0.8 }, { t: CUES.year, shake: 18 },
	{ t: CUES.sticker, shake: 14 }, ...CUES.reviewCards.map((t) => ({ t, shake: 14, flash: 0.1 })),
	{ t: CUES.finalHit, shake: 44, flash: 0.9 }, { t: CUES.outNow, shake: 14 },
]

function applyHits(t) {
	const frame = Math.round(t * FPS)
	let x = 0, y = 0, flash = 0
	for (const hit of HITS) {
		const age = t - hit.t
		if (age < 0 || age > 0.7) continue
		const amount = hit.shake * Math.exp(-age / 0.11)
		x += amount * hash(frame, hit.t)
		y += amount * hash(frame, hit.t + 9)
		if (hit.flash) flash = Math.max(flash, hit.flash * Math.exp(-age / 0.07))
	}
	put('shake', `translate(${x.toFixed(1)}px, ${y.toFixed(1)}px)`)
	$('flash').style.opacity = flash.toFixed(3)
	const open = prog(t, 16, 16.3) - prog(t, 41.7, 42.2) + prog(t, 46, 46.25)
	const bar = `${Math.round(132 * (1 - clamp(open)))}px`
	$('barTop').style.height = bar
	$('barBottom').style.height = bar
}

//--------------------------------------------------------------------------------
// Scenes
//--------------------------------------------------------------------------------

const within = (t, name, before = 0, after = 0) => t >= SCENES[name][0] - before && t < SCENES[name][1] + after

function studio(t) {
	if (!show('studio', within(t, 'studio'), 'flex')) return
	$('studio').style.opacity = 1 - prog(t, 1.4, 1.7)
	const flex = Math.sin(prog(t, 0.55, 1.35) * Math.PI * 3) * 16 * (1 - prog(t, 0.55, 1.35))
	put('studioArm', `scale(${outBack(prog(t, 0.1, 0.5))}) rotate(${flex}deg)`, prog(t, 0.1, 0.25))
	put('studioName', `translateY(${lerp(30, 0, outCubic(prog(t, 0.35, 0.8)))}px)`, prog(t, 0.35, 0.7))
	$('studioSub').style.opacity = prog(t, 0.8, 1.1)
}

function world(t) {
	if (!show('world', within(t, 'world'), 'flex')) return
	$('world').style.opacity = 1 - prog(t, 4.75, 5)
	put('worldA', `scale(${1 + 0.05 * prog(t, 1.8, 5)})`, prog(t, 1.85, 2.5))
	slam('worldB', t, CUES.liesSlam, { from: 2.4 })
	const jitter = Math.exp(-(t - CUES.liesSlam) / 0.5) * 9
	document.querySelector('#worldB .lie').style.transform = t > CUES.liesSlam
		? `translate(${jitter * hash(Math.round(t * FPS), 5)}px, ${jitter * 0.4 * hash(Math.round(t * FPS), 6)}px) skewX(${-6 + jitter * hash(Math.round(t * FPS), 7)}deg)`
		: ''
}

const BOARD = [
	['LateGameLarry', '170.1k', 170.1, '#9d6bff'], ['NanoNancy', '82.6k', 82.6, '#0073ff'], ['PorcPatty', '75.1k', 75.1, '#268c33'],
	['BomberBob', '72.2k', 72.2, '#ccadff'], ['WindmillWendy', '71.5k', 71.5, '#59e673'], ['FrontlineFred', '66.2k', 66.2, '#1aa68c'],
	['GeoGreg', '66.1k', 66.1, '#99ccff'], ['EarlyGameGary', '34.8k', 34.8, '#33d9f2'],
]
$('boardRows').innerHTML = BOARD.map(([name, value, , color], i) => `<li class="${i === 0 ? 'first' : i === 7 ? 'last' : ''}">
	<span class="fill" style="background:${color}"></span><span class="rank">#${i + 1}</span><span class="name">${i === 0 ? '👑 ' : ''}${name}</span><span class="value">${value}</span></li>`).join('')

function carried(t) {
	if (!show('carried', within(t, 'carried'))) return
	$('carried').style.opacity = 1 - prog(t, 7.8, 8)
	put('board', `translateX(${lerp(-1300, 0, outExpo(prog(t, 5, 5.55)))}px) rotate(-1.5deg)`)
	;[...$('boardRows').children].forEach((row, i) => {
		const u = outCubic(prog(t, 5.25 + i * 0.07, 5.6 + i * 0.07))
		row.style.opacity = u * (i === 7 ? 0.55 : 1)
		row.style.transform = `translateX(${lerp(-60, 0, u)}px)`
		row.querySelector('.fill').style.width = `${(BOARD[i][2] / 170.1) * 100 * outCubic(prog(t, 5.4 + i * 0.07, 6.2 + i * 0.07))}%`
	})
	put('chatLarry', `scale(${outBack(prog(t, CUES.chatPop, CUES.chatPop + 0.22))})`, prog(t, CUES.chatPop, CUES.chatPop + 0.05))
	put('chatGary', `scale(${outBack(prog(t, 7.4, 7.6))})`, prog(t, 7.4, 7.45))
}

// The chart: income growing e-fold every 9.5 minutes over 40 minutes, as the simulated game does.
const CHART = { w: 1500, h: 700, top: 67.4 }
{
	const points = []
	for (let m = 0; m <= 40; m += 0.25) {
		points.push(`${((m / 40) * CHART.w).toFixed(1)},${(CHART.h - (Math.exp(m / 9.5) / CHART.top) * 660).toFixed(2)}`)
	}
	$('chartLine').setAttribute('d', 'M' + points.join(' L'))
	$('chartArea').setAttribute('d', `M0,${CHART.h} L${points.join(' L')} L${CHART.w},${CHART.h} Z`)
	$('chartGrid').innerHTML = [0.25, 0.5, 0.75].map((f) => `<line x1="0" x2="${CHART.w}" y1="${CHART.h * f}" y2="${CHART.h * f}" stroke="rgba(255,255,255,0.13)" stroke-width="2" vector-effect="non-scaling-stroke"/>`).join('')
	// The first ten minutes: a quarter of the time, a sliver of the height.
	$('earlyBox').setAttribute('width', CHART.w / 4)
	$('earlyBox').setAttribute('y', CHART.h - 700 / 12)
	$('earlyBox').setAttribute('height', 700 / 12)
}
const ZOOMS = [[1, 1], [1.6, 2.3], [2.5, 5.2], [4, 12]]
const ZOOM_NAMES = ['1×', '4×', '16×', '64×']

function inflation(t) {
	if (!show('inflation', within(t, 'inflation'))) return
	const off = prog(t, 15.2, 15.45)
	put('inflation', `scaleY(${lerp(1, 0.004, inCubic(off))}) scaleX(${lerp(1, 1.3, off)})`, t >= 15.45 ? 0 : prog(t, 8, 8.25))
	$('chartRevealRect').setAttribute('width', CHART.w * inOut(prog(t, 8.15, 10.2)))
	put('inflationTag', `scale(${outBack(prog(t, 10.05, 10.3))})`, prog(t, 10.05, 10.1) * (1 - prog(t, 10.75, 10.85)))

	// Each "enhance" zooms into the bottom-left corner: the early game.
	let step = 0, since = 99
	CUES.enhance.forEach((cue, k) => {
		if (t >= cue) {
			step = k + 1
			since = t - cue
		}
	})
	const u = outExpo(prog(since, 0, 0.4))
	const [fromX, fromY] = ZOOMS[Math.max(0, step - 1)], [toX, toY] = ZOOMS[step]
	const zx = step ? lerp(fromX, toX, u) : 1, zy = step ? lerp(fromY, toY, u) : 1
	$('chartZoom').style.transform = `scale(${zx}, ${zy})`
	$('earlyMark').style.opacity = prog(t, 10.35, 10.6)
	$('zoomValue').textContent = ZOOM_NAMES[step]
	$('zoomHud').style.opacity = prog(t, 10.4, 10.7)

	// The finder frames what the next zoom will fill.
	const next = ZOOMS[Math.min(step + 1, 3)]
	const targetW = step < 3 ? CHART.w * (ZOOMS[step][0] / next[0]) : CHART.w, targetH = step < 3 ? CHART.h * (ZOOMS[step][1] / next[1]) : CHART.h
	const settle = step ? outCubic(prog(since, 0.45, 0.8)) : outCubic(prog(t, 10.3, 10.7))
	const finder = $('finder')
	finder.style.width = `${lerp(CHART.w, targetW, settle)}px`
	finder.style.height = `${lerp(CHART.h, targetH, settle)}px`
	finder.style.opacity = step === 3 ? 1 - prog(since, 0.3, 0.6) : prog(t, 10.3, 10.5)

	const flashAge = step ? since : 99
	put('enhance', `scale(${0.8 + 0.12 * step + 0.25 * outExpo(prog(flashAge, 0, 0.5))})`, flashAge < 0.6 ? 1 - inCubic(prog(flashAge, 0.25, 0.6)) : 0)
	put('earlyLabel', `translateX(${lerp(-60, 0, outExpo(prog(t, 13.7, 14.1)))}px)`, prog(t, 13.7, 13.9))
}

function title(t) {
	if (!show('title', within(t, 'title'), 'flex')) return
	const leave = inCubic(prog(t, 19.62, 20))
	put('title', `scale(${1 + 1.6 * leave})`, 1 - leave)
	;['wTime', 'wWeighted', 'wTeam', 'wStats'].forEach((id, k) => {
		slam(id, t, CUES.titleWords[k], { from: 3.4, dur: 0.26, extra: `rotate(${hash(k, 3) * 2}deg)` })
	})
	put('titleLockup', `scale(${1 + 0.05 * prog(t, 18, 20)})`)
	put('titleSub', `translateY(${lerp(24, 0, outCubic(prog(t, 18.1, 18.6)))}px)`, prog(t, 18.1, 18.5))
	slam('titleStamp', t, CUES.stamp, { from: 3, extra: 'rotate(-7deg)' })
}

// Where the widget's panel sits: [time, centre x, centre y, scale, tilt x, tilt y, roll, opacity, blur].
const WIDGET_KEYS = [
	[19.7, 960, 1560, 0.8, 22, 0, 0, 0, 0],
	[20.5, 615, 565, 0.88, 5, 13, -1, 1, 0],
	[27.95, 615, 565, 0.88, 5, 13, -1, 1, 0],
	[28.6, 1310, 555, 1.0, 4, -12, 1, 1, 0],
	[31.95, 1310, 555, 1.0, 4, -12, 1, 1, 0],
	[32.55, 960, 630, 0.8, 3, 0, 0, 1, 0],
	[35.95, 960, 630, 0.8, 3, 0, 0, 1, 0],
	// The table comes close: its rows have to be readable, the second team can run off the frame.
	[36.5, 1105, 745, 1.15, 2, 4, 0, 1, 0],
	[41.7, 1105, 745, 1.15, 2, 4, 0, 1, 0],
	[42.1, 1105, 900, 1.05, 2, 4, 0, 0, 0],
	[47.55, 960, 1500, 0.7, 34, 0, 0, 0, 0],
	[48.2, 960, 570, 0.74, 4, 0, 0, 1, 0],
	[49.5, 960, 570, 0.74, 4, 0, 0, 1, 0],
	[50.0, 960, 560, 1.02, 0, 0, 0, 0.4, 9],
	[53.8, 960, 560, 1.02, 0, 0, 0, 0.4, 9],
	[54.4, 1440, 610, 0.58, 5, -18, 1, 1, 0],
	[59.9, 1440, 610, 0.6, 5, -18, 1, 1, 0],
]

let replayer, drawn
function widget(t, frame) {
	const wrap = $('widgetWrap')
	if (!frame || t < 19.7) {
		wrap.style.display = 'none'
		return
	}
	let k = 0
	while (k < WIDGET_KEYS.length - 2 && t >= WIDGET_KEYS[k + 1][0]) k++
	const a = WIDGET_KEYS[k], b = WIDGET_KEYS[k + 1]
	const u = inOut(prog(t, a[0], b[0]))
	const [, cx, cy, scale, rx, ry, rz, opacity, blur] = a.map((value, i) => lerp(value, b[i], u))
	const pulse = 1 + 0.006 * beatPulse(t)
	wrap.style.display = 'block'
	wrap.style.opacity = opacity
	wrap.style.filter = blur > 0.05 ? `blur(${blur.toFixed(1)}px)` : 'none'
	wrap.style.transform = `translate(${cx - 750}px, ${cy - 470}px) rotateX(${rx + 0.7 * Math.cos(t * 0.7)}deg) rotateY(${ry + 1.4 * Math.sin(t * 0.9)}deg) rotateZ(${rz}deg) scale(${scale * pulse})`

	const id = `${frame.shot}:${frame.index}`
	if (id !== drawn) {
		replayer.draw(frame)
		drawn = id
	}
	$('glass').style.height = `${frame.panel[3]}px`
	// The live shot marks now, the graph's right edge.
	const live = show('nowLine', frame.shot === 'live')
	if (live) $('nowLine').style.opacity = (0.55 + 0.45 * beatPulse(t, 1)) * prog(t, 24.3, 24.7)
	const pointing = ['hover', 'modes', 'table'].includes(frame.shot) && frame.mouse[0] > 60
	$('cursor').style.display = pointing ? 'block' : 'none'
	$('cursor').style.transform = `translate(${frame.mouse[0] - 3}px, ${frame.mouse[1] - 2}px)`
	// The legacy sticker stays on the widget once slapped on.
	if (show('glSticker', t >= CUES.sticker)) slam('glSticker', t, CUES.sticker, { from: 3, extra: 'rotate(-7deg)' })

	// The table's verdicts, pinned to Larry's and Gary's rows.
	const rows = frame.rows
	const after = t >= CUES.viewClick
	for (const [who, boxId, tagId] of [['larry', 'rowLarry', 'tagLarry'], ['gary', 'rowGary', 'tagGary']]) {
		const row = rows?.[who]
		const tagAt = who === 'larry' ? (after ? CUES.viewClick + 0.05 : 37.1) : (after ? CUES.viewClick + 0.3 : 37.7)
		if (!row || t < tagAt) {
			$(boxId).style.display = 'none'
			$(tagId).style.display = 'none'
			continue
		}
		const winner = (who === 'larry') !== after
		const color = winner ? '#ffd75e' : after ? '#ff6b7a' : 'rgba(255,255,255,0.55)'
		const [x1, y1, x2, y2] = row.rect
		Object.assign($(boxId).style, {
			display: 'block', left: `${110 + x1}px`, top: `${40 + y1}px`, width: `${x2 - x1}px`, height: `${y2 - y1}px`,
			boxShadow: `0 0 0 3px ${color}, 0 0 26px ${color}`,
		})
		const tag = $(tagId)
		tag.textContent = who === 'larry'
			? (after ? '#1 → #8 💀' : '#1 👑')
			: (after ? '#8 → #1 🏆' : '#8')
		const sparkle = who === 'gary' && after ? 1 + 0.18 * Math.exp(-Math.abs(t - CUES.sparkle) / 0.12) : 1
		Object.assign(tag.style, {
			display: 'block', left: 'auto', right: `${1500 - 110 + 26}px`, top: `${40 + (y1 + y2) / 2 - 36}px`, color,
			textShadow: `0 0 18px ${color}, 0 0 4px #000, 0 4px 0 rgba(0,0,0,0.85)`, transformOrigin: '100% 50%',
			transform: `scale(${lerp(2.2, 1, outExpo(prog(t, tagAt, tagAt + 0.25))) * sparkle})`,
		})
	}
}

/** A side callout, sliding in and out with its scene. */
function callout(id, t, name, fromRight) {
	if (!show(id, within(t, name))) return
	const [start, end] = SCENES[name]
	const enter = outExpo(prog(t, start + 0.3, start + 0.85)), leave = prog(t, end - 0.25, end)
	put(id, `translateX(${(fromRight ? 1 : -1) * lerp(90, 0, enter)}px)`, prog(t, start + 0.3, start + 0.5) * (1 - leave))
}

function callouts(t, frame) {
	if (!show('callouts', t >= 20 && t < 42)) return
	$('miniLogo').style.opacity = prog(t, 20.1, 20.5) * (1 - prog(t, 41.7, 42))
	const clock = show('clock', t >= 20.3 && t < 28, 'flex')
	if (clock && frame) {
		const seconds = Math.floor(frame.time)
		$('clockValue').textContent = `${String(Math.floor(seconds / 60)).padStart(2, '0')}:${String(seconds % 60).padStart(2, '0')}`
		$('clockSpeed').textContent = t < 24 ? '▶▶▶' : '▶▶'
		$('clock').style.opacity = prog(t, 20.3, 20.6) * (1 - prog(t, 27.7, 28))
	}
	callout('coEra', t, 'timelapse', true)
	callout('coLive', t, 'live', true)
	callout('coHover', t, 'hover', false)
	if (within(t, 'live')) document.querySelector('#coLive .dot').style.opacity = 0.35 + 0.65 * beatPulse(t, 1)

	if (show('coModes', within(t, 'modes'))) {
		const names = ['NORMALIZED', 'ABSOLUTE', 'LINES', 'NORMALIZED']
		let step = 0
		CUES.modeClicks.forEach((cue, k) => { if (t >= cue) step = k + 1 })
		$('modeName').textContent = names[step]
		const since = step ? t - CUES.modeClicks[step - 1] : t - 32.3
		put('modeName', `scale(${lerp(1.5, 1, outExpo(prog(since, 0, 0.25)))})`, prog(t, 32.3, 32.45))
		$('coModes').style.opacity = prog(t, 32.25, 32.5) * (1 - prog(t, 35.75, 36))
	}
	if (show('coTable', within(t, 'table'))) {
		const after = t >= CUES.viewClick
		$('tableKicker').textContent = after ? 'TIME WEIGHTED SAYS' : 'THE RAW TABLE SAYS'
		$('tableHead').textContent = after ? 'GARY CARRIED' : 'LARRY CARRIED'
		$('tableText').innerHTML = after ? 'He carried the first 20 minutes. <b>Sorry, Larry.</b>' : 'Most metal produced. Case closed?'
		const since = after ? t - CUES.viewClick : t - 36.3
		put('tableHead', `scale(${lerp(1.6, 1, outExpo(prog(since, 0, 0.28)))})`)
		$('coTable').style.opacity = prog(t, 36.3, 36.5) * (1 - prog(t, 41.7, 42))
	}
}

function rmlui(t) {
	if (!show('rmlui', within(t, 'rmlui', 0, 0.25), 'flex')) return
	const fall = inCubic(prog(t, 44, 44.25))
	const flicker = 0.85 + 0.15 * hash(Math.round(t * FPS), 21)
	put('grave', `translateY(${lerp(420, 60, outCubic(prog(t, 42, 42.5)))}px) scale(${0.92 + 0.05 * prog(t, 42, 44)}) perspective(1400px) rotateX(${-82 * fall}deg)`, prog(t, 42, 42.3) * (1 - fall))
	$('candles').style.opacity = flicker
	slam('disabledStamp', t, CUES.disabled, { from: 3.2, extra: 'translateX(-50%) rotate(-11deg)' })
	if (t >= 44) $('disabledStamp').style.opacity = 1 - prog(t, 44, 44.2)
}

/** The build-up: the words land on the beat, then tremble harder until the drop. */
function hype(t) {
	if (!show('hype', within(t, 'hype'), 'flex')) return
	$('hypeKicker').style.opacity = prog(t, 44.2, 44.45)
	const tremble = 9 * prog(t, 45.3, 46), frame = Math.round(t * FPS)
	;['hypeA', 'hypeB'].forEach((id, k) => {
		slam(id, t, CUES.hypeWords[k], { from: 3, extra: `translate(${tremble * hash(frame, k)}px, ${tremble * hash(frame, k + 5)}px)` })
	})
}

// A sixteen-point starburst.
$('glNew').style.clipPath = `polygon(${Array.from({ length: 32 }, (_, k) => {
	const radius = k % 2 ? 40 : 50, angle = (k / 16) * Math.PI
	return `${(50 + radius * Math.cos(angle)).toFixed(1)}% ${(50 + radius * Math.sin(angle)).toFixed(1)}%`
}).join(', ')})`

/** The reveal, then the widget's numbers; the sticker itself rides on the widget. */
function opengl(t) {
	if (!show('opengl', within(t, 'opengl'))) return
	const leave = inCubic(prog(t, 47.6, 48))
	put('glReveal', `scale(${1 + 1.6 * leave})`, 1 - leave)
	slam('glWord', t, CUES.drop2, { from: 3.4, dur: 0.26 })
	slam('glYear', t, CUES.year, { from: 3, extra: 'translateX(-50%) rotate(-6deg)' })
	put('glNew', `rotate(14deg) scale(${outBack(prog(t, CUES.newBurst, CUES.newBurst + 0.2))})`, prog(t, CUES.newBurst, CUES.newBurst + 0.05))
	$('chips').style.opacity = 1 - prog(t, 49.6, 49.9)
	;[...$('chips').children].forEach((chip, k) => {
		const at = 48.25 + k * 0.25
		chip.style.transform = `scale(${outBack(prog(t, at, at + 0.2))})`
		chip.style.opacity = prog(t, at, at + 0.05)
	})
}

function reviews(t) {
	if (!show('reviews', within(t, 'reviews'), 'flex')) return
	$('reviews').style.opacity = 1 - prog(t, 53.75, 54)
	$('reviewsHead').style.opacity = prog(t, 50, 50.25)
	const tilts = [-3, 2.5, -1.5]
	CUES.reviewCards.forEach((cue, k) => {
		// Earlier cards sink behind the newer ones.
		const buried = CUES.reviewCards.slice(k + 1).reduce((sum, later) => sum + outCubic(prog(t, later, later + 0.3)), 0)
		const land = outExpo(prog(t, cue, cue + 0.28))
		put(`review${k + 1}`, `translateY(${-64 * buried + 30}px) rotate(${tilts[k]}deg) scale(${lerp(1.9, 1, land) * (1 - 0.07 * buried)})`, t < cue ? 0 : prog(t, cue, cue + 0.05) * (1 - 0.42 * Math.min(buried, 1.6)))
	})
}

function outro(t) {
	if (!show('outro', within(t, 'outro'))) return
	const lines = [...$('outroTitle').children]
	lines.forEach((line, k) => {
		const at = 54 + k * 0.14
		line.style.transform = `translateX(${lerp(-320, 0, outExpo(prog(t, at, at + 0.4)))}px)`
		line.style.opacity = prog(t, at, at + 0.06)
	})
	// The badge lands as the narrator says it, and the rest follows.
	const now = CUES.outNow
	put('outNow', `scale(${outBack(prog(t, now, now + 0.28)) * (1 + 0.035 * beatPulse(t))})`, prog(t, now, now + 0.05))
	;[...$('install').children].forEach((line, k) => {
		line.style.opacity = prog(t, now + 0.5 + k * 0.45, now + 0.9 + k * 0.45)
	})
	$('credit').style.opacity = prog(t, now + 1.5, now + 2)
}

let voice = VOICE
function caption(t) {
	const line = voice.findLast((entry) => entry.caption && t >= entry.t - 0.05 && t < (entry.end ?? entry.t + 2.5) + 0.3)
	const node = $('caption')
	node.style.display = line ? 'block' : 'none'
	if (line) node.textContent = line.caption
}

//--------------------------------------------------------------------------------
// Entry points for the capture script
//--------------------------------------------------------------------------------

window.renderAt = async (t, frame) => {
	const poster = t < POSTER.until
	if (poster) t = POSTER.shows
	drawBackdrop(t)
	applyHits(t)
	studio(t)
	world(t)
	carried(t)
	inflation(t)
	title(t)
	widget(t, frame)
	callouts(t, frame)
	rmlui(t)
	hype(t)
	opengl(t)
	reviews(t)
	outro(t)
	caption(poster ? -1 : t)
	await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
	return true
}

window.ready = (async () => {
	await Promise.all(['Exo2-Regular', 'Exo2-SemiBold', 'Exo2-Bold', 'Exo2-BoldItalic', 'Poppins-Regular', 'Poppins-Medium']
		.map((face) => document.fonts.load(`40px "${face}"`)))
	await window.Replayer.loadFonts()
	replayer = new window.Replayer($('widget'))
	const response = await fetch('build/voice.json')
	if (response.ok) voice = await response.json()
	await window.renderAt(0, null)
	return 'ready'
})()
