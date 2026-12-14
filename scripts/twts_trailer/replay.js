// Replays a frame recorded by director.lua on a WebGL canvas: coloured triangles (lines widened
// to quads) and text as textures, in the widget's own drawing order. Output is premultiplied, so
// the canvas composites over the page like the panel does over the game.
(() => {
	const MODE = { LINES: 1, LINE_LOOP: 2, LINE_STRIP: 3, TRIANGLES: 4, STRIP: 5, FAN: 6, QUADS: 7 }
	const FACES = ['Poppins-Regular', 'Poppins-Medium', 'Exo2-Regular', 'Exo2-SemiBold']

	const VERTEX = `
		attribute vec2 aPos; attribute vec4 aColor; attribute vec2 aUv;
		uniform vec2 uSize; varying vec4 vColor; varying vec2 vUv;
		void main() {
			vColor = aColor; vUv = aUv;
			gl_Position = vec4(aPos.x / uSize.x * 2.0 - 1.0, 1.0 - aPos.y / uSize.y * 2.0, 0.0, 1.0);
		}`
	const FRAGMENT = `
		precision mediump float;
		uniform sampler2D uTex; uniform float uTextured; varying vec4 vColor; varying vec2 vUv;
		void main() {
			gl_FragColor = uTextured > 0.5 ? texture2D(uTex, vUv) : vec4(vColor.rgb * vColor.a, vColor.a);
		}`

	function compile(gl, type, source) {
		const shader = gl.createShader(type)
		gl.shaderSource(shader, source)
		gl.compileShader(shader)
		if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader))
		return shader
	}

	const css = (c) => `rgba(${c >>> 24},${(c >>> 16) & 255},${(c >>> 8) & 255},${(c & 255) / 255})`

	class Replayer {
		constructor(canvas) {
			this.canvas = canvas
			const gl = canvas.getContext('webgl', { antialias: true, premultipliedAlpha: true, preserveDrawingBuffer: true })
			if (!gl) throw new Error('no WebGL')
			this.gl = gl
			const program = gl.createProgram()
			gl.attachShader(program, compile(gl, gl.VERTEX_SHADER, VERTEX))
			gl.attachShader(program, compile(gl, gl.FRAGMENT_SHADER, FRAGMENT))
			gl.linkProgram(program)
			gl.useProgram(program)
			this.loc = {
				pos: gl.getAttribLocation(program, 'aPos'), color: gl.getAttribLocation(program, 'aColor'),
				uv: gl.getAttribLocation(program, 'aUv'), size: gl.getUniformLocation(program, 'uSize'),
				textured: gl.getUniformLocation(program, 'uTextured'),
			}
			this.buffer = gl.createBuffer()
			gl.bindBuffer(gl.ARRAY_BUFFER, this.buffer)
			// x, y, u, v as floats, then rgba bytes: 20 bytes a vertex.
			gl.enableVertexAttribArray(this.loc.pos)
			gl.enableVertexAttribArray(this.loc.uv)
			gl.enableVertexAttribArray(this.loc.color)
			gl.vertexAttribPointer(this.loc.pos, 2, gl.FLOAT, false, 20, 0)
			gl.vertexAttribPointer(this.loc.uv, 2, gl.FLOAT, false, 20, 8)
			gl.vertexAttribPointer(this.loc.color, 4, gl.UNSIGNED_BYTE, true, 20, 16)
			gl.enable(gl.BLEND)
			gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
			gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true)
			this.textCanvas = document.createElement('canvas')
			this.textCtx = this.textCanvas.getContext('2d', { willReadFrequently: true })
			this.textures = new Map()
			this.capHeights = {}
			this.frameNo = 0
			this.data = new ArrayBuffer(1 << 22)
			this.floats = new Float32Array(this.data)
			this.bytes = new Uint8Array(this.data)
		}

		static async loadFonts() {
			await Promise.all(FACES.map((face) => document.fonts.load(`20px "${face}"`)))
		}

		vertex(n, x, y, c, u = 0, v = 0) {
			const f = n * 5
			this.floats[f] = x
			this.floats[f + 1] = y
			this.floats[f + 2] = u
			this.floats[f + 3] = v
			const b = n * 20 + 16
			this.bytes[b] = c >>> 24
			this.bytes[b + 1] = (c >>> 16) & 255
			this.bytes[b + 2] = (c >>> 8) & 255
			this.bytes[b + 3] = c & 255
			return n + 1
		}

		segment(n, ax, ay, ac, bx, by, bc, width) {
			// GL lines one pixel wide land on whole pixels: keep them crisp.
			const odd = Math.round(width) % 2 === 1
			if (ay === by) ay = by = odd ? Math.floor(ay) + 0.5 : Math.round(ay)
			if (ax === bx) ax = bx = odd ? Math.floor(ax) + 0.5 : Math.round(ax)
			const dx = bx - ax, dy = by - ay
			const length = Math.hypot(dx, dy) || 1
			const nx = (-dy / length) * width / 2, ny = (dx / length) * width / 2
			n = this.vertex(n, ax + nx, ay + ny, ac)
			n = this.vertex(n, ax - nx, ay - ny, ac)
			n = this.vertex(n, bx + nx, by + ny, bc)
			n = this.vertex(n, ax - nx, ay - ny, ac)
			n = this.vertex(n, bx - nx, by - ny, bc)
			return this.vertex(n, bx + nx, by + ny, bc)
		}

		geometry(prims) {
			let n = 0
			for (const p of prims) {
				const mode = p[0], width = p[1]
				const count = (p.length - 2) / 3
				const at = (i) => 2 + i * 3
				const put = (i) => { n = this.vertex(n, p[at(i)], p[at(i) + 1], p[at(i) + 2]) }
				const line = (i, j) => {
					n = this.segment(n, p[at(i)], p[at(i) + 1], p[at(i) + 2], p[at(j)], p[at(j) + 1], p[at(j) + 2], Math.max(1, width))
				}
				if (mode === MODE.TRIANGLES) for (let i = 0; i < count; i++) put(i)
				else if (mode === MODE.STRIP) for (let i = 0; i + 2 < count; i++) { put(i); put(i + 1); put(i + 2) }
				else if (mode === MODE.FAN) for (let i = 1; i + 1 < count; i++) { put(0); put(i); put(i + 1) }
				else if (mode === MODE.QUADS) for (let i = 0; i + 3 < count; i += 4) { put(i); put(i + 1); put(i + 2); put(i); put(i + 2); put(i + 3) }
				else if (mode === MODE.LINES) for (let i = 0; i + 1 < count; i += 2) line(i, i + 1)
				else {
					for (let i = 0; i + 1 < count; i++) line(i, i + 1)
					if (mode === MODE.LINE_LOOP && count > 2) line(count - 1, 0)
				}
			}
			const gl = this.gl
			gl.uniform1f(this.loc.textured, 0)
			gl.bufferData(gl.ARRAY_BUFFER, new Uint8Array(this.data, 0, n * 20), gl.STREAM_DRAW)
			gl.drawArrays(gl.TRIANGLES, 0, n)
		}

		capHeight(face) {
			if (!this.capHeights[face]) {
				this.textCtx.font = `100px "${face}"`
				this.capHeights[face] = this.textCtx.measureText('H').actualBoundingBoxAscent / 100
			}
			return this.capHeights[face]
		}

		textTexture(face, text, size, opts, color, outline) {
			const key = `${face}|${size}|${opts}|${color}|${outline}|${text}`
			let entry = this.textures.get(key)
			if (entry) {
				entry.used = this.frameNo
				return entry
			}
			const gl = this.gl, ctx = this.textCtx
			const font = `${size}px "${face}"`
			ctx.font = font
			ctx.fontKerning = 'none'
			const width = ctx.measureText(text).width
			const pad = Math.ceil(size * 0.3) + 2
			const w = Math.ceil(width) + pad * 2, h = Math.ceil(size * 1.5) + pad * 2
			this.textCanvas.width = w
			this.textCanvas.height = h
			ctx.font = font
			ctx.fontKerning = 'none'
			ctx.textBaseline = 'alphabetic'
			const baseline = pad + Math.round(size * 1.1)
			if (opts.includes('o')) {
				ctx.lineJoin = 'round'
				ctx.lineWidth = Math.max(1.5, size * 0.17)
				ctx.strokeStyle = css(outline)
				ctx.strokeText(text, pad, baseline)
			}
			ctx.fillStyle = css(color)
			ctx.fillText(text, pad, baseline)
			const texture = gl.createTexture()
			gl.bindTexture(gl.TEXTURE_2D, texture)
			gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, this.textCanvas)
			gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
			gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
			gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
			gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
			entry = { texture, w, h, pad, baseline, width, used: this.frameNo }
			this.textures.set(key, entry)
			return entry
		}

		text(face, text, x, y, size, opts, color, outline) {
			if (!text) return
			const entry = this.textTexture(face, text, size, opts, color, outline)
			let left = x - entry.pad
			if (opts.includes('r')) left -= entry.width
			else if (opts.includes('c')) left -= entry.width / 2
			// 'v' centres the capitals on y; otherwise y is the baseline.
			const baselineY = opts.includes('v') ? y + (this.capHeight(face) * size) / 2 : y
			const top = Math.round(baselineY - entry.baseline)
			left = Math.round(left)
			let n = 0
			n = this.vertex(n, left, top, 0, 0, 0)
			n = this.vertex(n, left + entry.w, top, 0, 1, 0)
			n = this.vertex(n, left + entry.w, top + entry.h, 0, 1, 1)
			n = this.vertex(n, left, top, 0, 0, 0)
			n = this.vertex(n, left + entry.w, top + entry.h, 0, 1, 1)
			n = this.vertex(n, left, top + entry.h, 0, 0, 1)
			const gl = this.gl
			gl.uniform1f(this.loc.textured, 1)
			gl.bindTexture(gl.TEXTURE_2D, entry.texture)
			gl.bufferData(gl.ARRAY_BUFFER, new Uint8Array(this.data, 0, n * 20), gl.STREAM_DRAW)
			gl.drawArrays(gl.TRIANGLES, 0, n)
		}

		/** Draws a recorded frame (a parsed line of a shot file). */
		draw(frame) {
			const gl = this.gl
			this.frameNo++
			gl.viewport(0, 0, this.canvas.width, this.canvas.height)
			gl.uniform2f(this.loc.size, this.canvas.width, this.canvas.height)
			gl.clearColor(0, 0, 0, 0)
			gl.clear(gl.COLOR_BUFFER_BIT)
			for (const batch of frame.b) {
				if (batch[0] === 'g') this.geometry(batch[1])
				else this.text(batch[1], batch[2], batch[3], batch[4], batch[5], batch[6], batch[7], batch[8])
			}
			for (const [key, entry] of this.textures) {
				if (this.frameNo - entry.used > 90) {
					gl.deleteTexture(entry.texture)
					this.textures.delete(key)
				}
			}
		}
	}

	window.Replayer = Replayer
})()
