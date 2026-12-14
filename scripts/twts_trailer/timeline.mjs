// The trailer's clock, shared by the audio (audio.mjs) and the picture (trailer.js). Music runs
// at 120 BPM: a beat is 0.5 s, a bar 2 s, and the scenes cut on bars.
export const FPS = 30
export const DURATION = 60
// The first frames flash the finished title shot: Discord takes a video's first frame as its thumbnail.
export const POSTER = { until: 0.1, shows: 59 }

/** Scenes as [start, end) in seconds. */
export const SCENES = {
	studio: [0, 1.7],
	world: [1.7, 5],
	carried: [5, 8],
	inflation: [8, 16],
	title: [16, 20],
	timelapse: [20, 24],
	live: [24, 28],
	hover: [28, 32],
	modes: [32, 36],
	table: [36, 42],
	rmlui: [42, 44],
	hype: [44, 46],
	opengl: [46, 50],
	reviews: [50, 54],
	outro: [54, 60],
}

/** The narrator: wav name in build/tts, when it starts, and the caption shown with it. */
export const VOICE = [
	{ id: 'world', t: 1.75, caption: 'In a world… where raw totals lie.' },
	{ id: 'carried', t: 5.15, caption: 'One man… says he carried.' },
	{ id: 'eat', t: 8.15, caption: 'But late game numbers… eat everything.' },
	{ id: 'enhance1', t: 10.8, caption: 'Enhance.' },
	{ id: 'enhance2', t: 11.8, caption: 'Enhance.' },
	{ id: 'enhance3', t: 12.8, caption: 'ENHANCE!' },
	{ id: 'there', t: 13.8, caption: 'Your whole early game.' },
	{ id: 'time', t: 15.98 },
	{ id: 'weighted', t: 16.48 },
	{ id: 'team', t: 16.98 },
	{ id: 'stats', t: 17.48 },
	{ id: 'era', t: 20.3, caption: 'Every window, judged against its own era.' },
	{ id: 'live', t: 24.3, caption: 'Live. Every second.' },
	{ id: 'hover', t: 28.3, caption: 'Hover a band. Dim the rest.' },
	{ id: 'modes', t: 32.3, caption: 'Three graph modes.' },
	{ id: 'table', t: 36.2, caption: 'And the table… tells the truth.' },
	{ id: 'sorry', t: 39.6, caption: 'Sorry, Larry.' },
	{ id: 'old', t: 42.05, caption: 'The old one got disabled.' },
	{ id: 'hot', t: 43.95, caption: 'Rebuilt with the hottest graphics tech…' },
	{ id: 'year', t: 46.1, caption: '…of 1992.' },
	{ id: 'sticker', t: 48.1, caption: 'OpenGL compatible.' },
	{ id: 'outtitle', t: 54.14, caption: 'Time Weighted Team Stats.' },
	{ id: 'outnow', t: 56, caption: 'Out now.' },
]

/** Moments the picture and the sound effects share. */
export const CUES = {
	studioHit: 0.15,
	liesSlam: 3.55,
	chatPop: 6.7,
	enhance: [10.8, 11.8, 12.8],
	drop: 16,
	titleWords: [16, 16.5, 17, 17.5],
	stamp: 19,
	modeClicks: [33, 34, 35],
	viewClick: 39,
	sparkle: 40.4,
	bell: 42,
	disabled: 43,
	hypeWords: [44.5, 45],
	drop2: 46,
	year: 46.5,
	newBurst: 47,
	sticker: 48.5,
	reviewCards: [50.2, 51.3, 52.4],
	finalHit: 54,
	outNow: 56,
}

/** The widget shot and frame showing at `t`, or null: recorded by director.lua at 30 fps. */
export function widgetShot(t) {
	if (t < POSTER.until) return { shot: 'hero', frame: 0 }
	if (t >= 19.7 && t < 20) return { shot: 'timelapse', frame: 0 } // already rising as the title leaves
	const shots = [['timelapse', 20, 24], ['live', 24, 28], ['hover', 28, 32], ['modes', 32, 36], ['table', 36, 42]]
	for (const [shot, from, to] of shots) {
		if (t >= from && t < to) return { shot, frame: Math.min(Math.round((t - from) * FPS), Math.round((to - from) * FPS) - 1) }
	}
	if (t >= 47.5) return { shot: 'hero', frame: 0 }
	return null
}
