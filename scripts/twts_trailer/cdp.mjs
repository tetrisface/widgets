// Headless Chrome over the DevTools protocol, with a static server for the trailer's files.
// No dependencies: Node's own http, child_process and WebSocket.
import { spawn } from 'node:child_process'
import { createServer } from 'node:http'
import { readFile, mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { extname, join, normalize } from 'node:path'
import { fileURLToPath } from 'node:url'

export const ROOT = fileURLToPath(new URL('.', import.meta.url))
const FONTS = 'C:/Users/a/git/Beyond-All-Reason/fonts'
const CHROME = 'C:/Program Files/Google/Chrome/Application/chrome.exe'
const TYPES = {
	'.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css',
	'.json': 'application/json', '.otf': 'font/otf', '.ttf': 'font/ttf', '.png': 'image/png',
	'.wav': 'audio/wav', '.svg': 'image/svg+xml',
}

/** Serves the project folder, and BAR's fonts under /fonts/. */
export async function serve() {
	const server = createServer(async (request, response) => {
		const path = decodeURIComponent(new URL(request.url, 'http://x').pathname)
		const file = path.startsWith('/fonts/')
			? join(FONTS, normalize(path.slice(7)))
			: join(ROOT, normalize(path))
		try {
			const body = await readFile(file)
			response.writeHead(200, { 'content-type': TYPES[extname(file)] ?? 'application/octet-stream', 'cache-control': 'no-store' })
			response.end(body)
		} catch {
			response.writeHead(404)
			response.end('not found')
		}
	})
	await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
	return { url: `http://127.0.0.1:${server.address().port}`, close: () => server.close() }
}

/** Launches Chrome and returns a session on its first page. */
export async function launch({ width = 1920, height = 1080 } = {}) {
	const profile = await mkdtemp(join(tmpdir(), 'twts-trailer-'))
	const chrome = spawn(CHROME, [
		'--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
		`--window-size=${width},${height}`, '--force-device-scale-factor=1', '--hide-scrollbars',
		'--no-first-run', '--no-default-browser-check', '--mute-audio',
		'--disable-background-timer-throttling', '--disable-renderer-backgrounding',
		'--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--enable-gpu',
		'about:blank',
	], { stdio: ['ignore', 'ignore', 'pipe'] })

	const browserUrl = await new Promise((resolve, reject) => {
		let log = ''
		chrome.stderr.on('data', (chunk) => {
			log += chunk
			const match = log.match(/DevTools listening on (ws:\/\/\S+)/)
			if (match) resolve(match[1])
		})
		chrome.on('exit', () => reject(new Error('Chrome exited: ' + log.slice(-400))))
	})
	const port = new URL(browserUrl).port
	const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
	const page = targets.find((target) => target.type === 'page')

	const socket = new WebSocket(page.webSocketDebuggerUrl)
	await new Promise((resolve, reject) => {
		socket.onopen = resolve
		socket.onerror = reject
	})
	let nextId = 1
	const pending = new Map()
	const listeners = []
	socket.onmessage = (event) => {
		const message = JSON.parse(event.data)
		if (message.id) {
			const { resolve, reject } = pending.get(message.id)
			pending.delete(message.id)
			if (message.error) reject(new Error(message.error.message))
			else resolve(message.result)
			return
		}
		for (const listener of listeners) listener(message)
	}
	const send = (method, params = {}) => new Promise((resolve, reject) => {
		const id = nextId++
		pending.set(id, { resolve, reject })
		socket.send(JSON.stringify({ id, method, params }))
	})

	await send('Page.enable')
	await send('Runtime.enable')
	// The window's viewport is smaller than its size: pin the page to the exact frame.
	await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
	listeners.push((message) => {
		if (message.method === 'Runtime.exceptionThrown') {
			console.error('[page error]', message.params.exceptionDetails.exception?.description ?? message.params.exceptionDetails.text)
		}
		if (message.method === 'Runtime.consoleAPICalled' && ['error', 'warning'].includes(message.params.type)) {
			console.error('[page]', message.params.args.map((arg) => arg.value ?? arg.description).join(' '))
		}
	})

	return {
		send,
		/** Navigates and waits for the load event. */
		async open(url) {
			const loaded = new Promise((resolve) => {
				const listener = (message) => {
					if (message.method === 'Page.loadEventFired') {
						listeners.splice(listeners.indexOf(listener), 1)
						resolve()
					}
				}
				listeners.push(listener)
			})
			await send('Page.navigate', { url })
			await loaded
		},
		/** Evaluates an expression (awaiting a promise) and returns its JSON value. */
		async evaluate(expression) {
			const result = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })
			if (result.exceptionDetails) {
				throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text)
			}
			return result.result.value
		},
		/** A screenshot of the viewport as a Buffer. */
		async screenshot(format = 'png', quality) {
			const { data } = await send('Page.captureScreenshot', { format, quality, optimizeForSpeed: true })
			return Buffer.from(data, 'base64')
		},
		async close() {
			socket.close()
			chrome.kill()
			await new Promise((resolve) => setTimeout(resolve, 300))
			await rm(profile, { recursive: true, force: true }).catch(() => {})
		},
	}
}
