// Screenshots a page of the project once its `window.ready` promise resolves.
// Usage: node snap.mjs <path?query> <out.png> [width] [height]
import { writeFile } from 'node:fs/promises'
import { launch, serve } from './cdp.mjs'

const [path, out, width = '1920', height = '1080'] = process.argv.slice(2)
const server = await serve()
const chrome = await launch({ width: Number(width), height: Number(height) })
await chrome.open(`${server.url}/${path}`)
console.log('ready:', await chrome.evaluate('window.ready'))
await chrome.evaluate('new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))')
await writeFile(out, await chrome.screenshot())
await chrome.close()
server.close()
