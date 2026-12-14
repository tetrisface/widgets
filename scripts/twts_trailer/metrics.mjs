// Measures glyph advances of the widget's four faces in Chrome and writes them as a Lua table,
// so the mock fonts give the widget the text widths it gets in BAR.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { launch, serve, ROOT } from './cdp.mjs'

const FACES = ['Poppins-Regular', 'Poppins-Medium', 'Exo2-Regular', 'Exo2-SemiBold']

const server = await serve()
const chrome = await launch({ width: 400, height: 300 })
await chrome.open(`${server.url}/metrics.html`)
const advances = await chrome.evaluate(`(async () => {
	const faces = ${JSON.stringify(FACES)}
	await Promise.all(faces.map((face) => document.fonts.load('100px "' + face + '"')))
	const ctx = document.createElement('canvas').getContext('2d')
	ctx.fontKerning = 'none'
	const codes = []
	for (let c = 32; c < 127; c++) codes.push(c)
	codes.push(0xd7, 0x2026, 0xb7, 0x2013, 0x2014, 0x2022, 0x2192, 0x25b2, 0x25bc)
	const out = {}
	for (const face of faces) {
		ctx.font = '100px "' + face + '"'
		out[face] = Object.fromEntries(codes.map((c) => [c, ctx.measureText(String.fromCodePoint(c)).width / 100]))
	}
	return out
})()`)
await chrome.close()
server.close()

const lua = ['return {']
for (const face of FACES) {
	const entries = Object.entries(advances[face]).map(([code, width]) => `[${code}]=${width.toFixed(4)}`)
	lua.push(`\t['${face}'] = { ${entries.join(', ')} },`)
}
lua.push('}')
await mkdir(join(ROOT, 'build'), { recursive: true })
await writeFile(join(ROOT, 'build', 'metrics.lua'), lua.join('\n') + '\n')
console.log('wrote build/metrics.lua:', FACES.map((face) => `${face} "0"=${advances[face][48].toFixed(3)}`).join(', '))
