// The trailer's clock, shared by the audio (audio.mjs) and the picture (trailer.js). Music runs
// at 120 BPM: a beat is 0.5 s, a bar 2 s, and the scenes cut on bars.
export const FPS = 30
export const DURATION = 67
// The first frames flash the finished title shot: Discord takes a video's first frame as its thumbnail.
export const POSTER = { until: 0.1, shows: 57.6 }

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
	rmlui: [42, 49],
	reviews: [49, 54],
	outro: [54, 60],
	stinger: [60, 67],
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
	{ id: 'old', t: 42.05, caption: 'The old one ran on RmlUi. It got disabled.' },
	{ id: 'opengl', t: 46.7, caption: 'This one is plain OpenGL.' },
	{ id: 'outnow', t: 54.4, caption: 'Time Weighted Team Stats. Out now.' },
	{ id: 'robot', t: 60.5 },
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
	bells: [42, 44],
	disabled: 45,
	drop2: 46,
	openglStamp: 48,
	reviewCards: [49.5, 51, 52.5],
	finalHit: 54,
	ding: 66.05,
}

/** The widget shot and frame showing at `t`, or null: recorded by director.lua at 30 fps. */
export function widgetShot(t) {
	if (t < POSTER.until) return { shot: 'hero', frame: 0 }
	if (t >= 19.7 && t < 20) return { shot: 'timelapse', frame: 0 } // already rising as the title leaves
	const shots = [['timelapse', 20, 24], ['live', 24, 28], ['hover', 28, 32], ['modes', 32, 36], ['table', 36, 42]]
	for (const [shot, from, to] of shots) {
		if (t >= from && t < to) return { shot, frame: Math.min(Math.round((t - from) * FPS), Math.round((to - from) * FPS) - 1) }
	}
	if (t >= 46 && t < 60) return { shot: 'hero', frame: 0 }
	return null
}
