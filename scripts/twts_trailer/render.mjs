// Captures the trailer from headless Chrome, a screenshot per frame.
//   node render.mjs --stills 3.6,16.2,30   stills at those seconds, into build/preview/
//   node render.mjs [--workers 4]          every frame, piped to ffmpeg, into build/picture.mkv
//   node render.mjs --range 0,300 --out f  frames [0, 300) into file f (what the workers run)
import { spawn } from 'node:child_process'
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { launch, serve, ROOT } from './cdp.mjs'
import { DURATION, FPS, widgetShot } from './timeline.mjs'

const args = process.argv.slice(2)
const option = (name) => (args.includes(name) ? args[args.indexOf(name) + 1] : undefined)
const BUILD = join(ROOT, 'build')
const TOTAL = Math.round(DURATION * FPS)

const shots = new Map()
async function widgetFrame(t) {
	const at = widgetShot(t)
	if (!at) return 'null'
	if (!shots.has(at.shot)) {
		shots.set(at.shot, (await readFile(join(BUILD, 'shots', `${at.shot}.jsonl`), 'utf8')).trim().split('\n'))
	}
	return `Object.assign(${shots.get(at.shot)[at.frame]}, { shot: '${at.shot}', index: ${at.frame} })`
}

async function openTrailer() {
	const server = await serve()
	const chrome = await launch()
	await chrome.open(`${server.url}/trailer.html`)
	await chrome.evaluate('window.ready')
	return {
		async shoot(t) {
			await chrome.evaluate(`window.renderAt(${t}, ${await widgetFrame(t)})`)
			return chrome.screenshot()
		},
		async close() {
			await chrome.close()
			server.close()
		},
	}
}

function ffmpeg(parameters, input) {
	const child = spawn('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', ...parameters], { stdio: [input ? 'pipe' : 'ignore', 'inherit', 'inherit'] })
	const done = new Promise((resolve, reject) => child.on('exit', (code) => (code === 0 ? resolve() : reject(new Error(`ffmpeg exited ${code}`)))))
	return { child, done }
}

if (option('--stills')) {
	await mkdir(join(BUILD, 'preview'), { recursive: true })
	const trailer = await openTrailer()
	for (const t of option('--stills').split(',').map(Number)) {
		await writeFile(join(BUILD, 'preview', `t_${t.toFixed(2).padStart(5, '0')}.png`), await trailer.shoot(t))
	}
	await trailer.close()
} else if (option('--range')) {
	const [from, to] = option('--range').split(',').map(Number)
	const trailer = await openTrailer()
	const encoder = ffmpeg(['-f', 'image2pipe', '-framerate', String(FPS), '-c:v', 'png', '-i', '-',
		'-c:v', 'libx264', '-preset', 'veryfast', '-crf', '10', '-pix_fmt', 'yuv444p', option('--out')], true)
	for (let frame = from; frame < to; frame++) {
		const png = await trailer.shoot(frame / FPS)
		if (!encoder.child.stdin.write(png)) await new Promise((resolve) => encoder.child.stdin.once('drain', resolve))
		if ((frame - from) % 150 === 0) console.log(`frames ${from}-${to}: at ${frame}`)
	}
	encoder.child.stdin.end()
	await encoder.done
	await trailer.close()
} else {
	const workers = Number(option('--workers') ?? 4)
	const size = Math.ceil(TOTAL / workers)
	const started = Date.now()
	const segments = []
	await Promise.all(Array.from({ length: workers }, (_, k) => {
		const from = k * size, to = Math.min(TOTAL, from + size)
		const out = join(BUILD, `segment_${k}.mkv`)
		segments.push(out)
		const child = spawn(process.execPath, [fileURLToPath(import.meta.url), '--range', `${from},${to}`, '--out', out], { stdio: 'inherit' })
		return new Promise((resolve, reject) => child.on('exit', (code) => (code === 0 ? resolve() : reject(new Error(`worker ${k} exited ${code}`)))))
	}))
	await writeFile(join(BUILD, 'segments.txt'), segments.map((file) => `file '${file.replaceAll('\\', '/')}'`).join('\n'))
	await ffmpeg(['-f', 'concat', '-safe', '0', '-i', join(BUILD, 'segments.txt'), '-c', 'copy', join(BUILD, 'picture.mkv')]).done
	console.log(`picture.mkv: ${TOTAL} frames in ${((Date.now() - started) / 1000).toFixed(0)} s`)
}
