// The app's sky, as Sources/CorralUI/Sky.swift draws it, on the graphics card so it can fill a
// screen. Every pixel gets an amount of light, the light picks one of the hour's nine colours, and
// where it falls between two, pixels take turns.

export type Hour = "sunset" | "night" | "dawn"

/** A rectangle with words in it. The light sinks around them. */
export type Words = [x: number, y: number, width: number, height: number]

export type View = {
  width: number
  height: number
  /** How big a pixel is. */
  pixel: number
  scale: number
  sun: [x: number, y: number]
  /** What the hills are measured from. */
  ground: [x: number, y: number]
  words: Words[]
  /** How much of the sun or the moon is left when words come close, from 0 to 1. */
  disc?: number
}

type Look = { radius: number; spread: number; power: number; stars: number; colors: number[] }

const looks: Record<Hour, Look> = {
  sunset: { radius: 21, spread: 1, power: 1, stars: 5, colors: [0x141414, 0x1d1628, 0x33193b, 0x611d36, 0xa62f1b, 0xff5214, 0xff8a24, 0xffb834, 0xffe9be] },
  night: { radius: 12, spread: 0.72, power: 0.78, stars: 13, colors: [0x141414, 0x131a2b, 0x15254a, 0x1b3b82, 0x3560c8, 0x5f8dff, 0x97b9ff, 0xcbddff, 0xf6f8ff] },
  dawn: { radius: 16, spread: 1.15, power: 0.95, stars: 3, colors: [0x141414, 0x171a30, 0x262558, 0x4b3584, 0x8e4a9e, 0xe0637f, 0xff8a5c, 0xffbe73, 0xffefcb] },
}

const vertex = `#version 300 es
void main() { gl_Position = vec4(vec2(gl_VertexID == 1 ? 3 : -1, gl_VertexID == 2 ? 3 : -1), 0, 1); }`

const fragment = `#version 300 es
precision highp float;
precision highp int;
out vec4 color;
uniform vec2 cells;
uniform float pixel, scale, time, brightness, progress, disc;
uniform bool header;
uniform vec4 words[4];
uniform vec2 ground;
// The hour that's here, then the one on its way out.
uniform vec3 colors[18];
uniform vec4 looks[2]; // radius, spread, power, how many stars
uniform vec3 suns[2];  // where, and 1 for the moon, 0 for the setting sun, -1 for the rising one

const float PI = 3.14159265;
const vec4 places[13] = vec4[](
  vec4(148, 16, 1, .9), vec4(180, 36, 0, .8), vec4(126, 46, 0, .5), vec4(194, 8, 0, .6), vec4(212, 54, 0, .5),
  vec4(240, 58, 1, .8), vec4(336, 54, 1, .8), vec4(358, 66, 0, .6), vec4(312, 50, 0, .6), vec4(246, 7, 0, .6),
  vec4(300, 7, 0, .5), vec4(344, 8, 1, .7), vec4(376, 46, 0, .5));

// When a cell turns from one colour to the next, among the 64 around it.
float turn(ivec2 c) {
  int v = 0, y = c.y, x = c.x ^ c.y;
  for (int i = 0; i < 3; i++) v = v << 2 | (x >> i & 1) << 1 | (y >> i & 1);
  return (float(v) + .5) / 64.;
}

float crest(int hill, float x) {
  if (hill == 0) return 7.5 + 4. * cos(x / 27.) + .9 * sin(x / 7.);
  if (hill == 1) return 20. + 4. * cos(x / 38. + 2.2);
  return 30. + 3. * cos(x / 51. + .9);
}

float fan(float u, float v) {
  return .5 + (v + sin((u * 1.6 - .08) * PI) * .15 - .30) / ((.10 + .95 * pow(max(0., u), 1.3)) * 1.2);
}

float room(vec2 p, vec2 size) {
  float room = header ? (.28 + .72 * smoothstep(90., 240., p.x)) * (1. - smoothstep(size.y - 14., size.y, p.y)) : 1.;
  for (int i = 0; i < 4; i++) {
    if (words[i].z <= 0.) continue;
    vec2 from = p - words[i].xy - words[i].zw / 2., half_ = words[i].zw / 2.;
    // An oval on the page, so the dark has no corners.
    room *= .3 + .7 * (header ? smoothstep(0., 16., length(max(abs(from) - half_, 0.)))
                              : smoothstep(.6, 1.25, length(from / (half_ + vec2(110, 70)))));
  }
  return room;
}

// How much light a point gets, then 1 for the sky, -1 for a hill and -2 for the sun or the moon.
vec2 lightAt(vec2 p, vec2 size, vec4 look, vec3 sun) {
  vec2 d = (p - sun.xy) / scale, g = (p - ground) / scale;
  for (int hill = 2; hill >= 0; hill--) {
    float depth = g.y - crest(hill, g.x);
    if (depth <= 0.) continue;
    float near = exp(-pow(d.x / float(104 - hill * 14), 2.));
    float slope = hill == 0 ? .14 + .24 * near + (.08 + .40 * near) * exp(-depth / 2.) - .004 * depth
                : hill == 1 ? .05 + .13 * near + (.05 + .30 * near) * exp(-depth / 1.6) : 0.;
    return vec2(max(0., slope) * look.z * (.45 + .55 * smoothstep(-280., -110., d.x)), -1);
  }
  float away = length(d);
  if (sun.z > 0.) {
    if (away < look.x && length(d - look.x * vec2(.5, -.28)) > look.x * .88) return vec2(.999, -2);
  } else if (away < look.x) return vec2(1. - .16 * smoothstep(look.x * .1, look.x, away), -2);
  float out_ = length(vec2(d.x / 1.6, d.y));
  float glow = look.z * (.66 * exp(-out_ / (30. * look.y)) + .40 * exp(-out_ / (88. * look.y)));
  float cloud = .2 * glow * smoothstep(.02, .25, glow) * (1. - smoothstep(.62, .8, glow));
  float angle = fan(p.x / size.x, p.y / (size.y * 1.27)) * 28.3;
  return vec2(glow + cloud * sin(angle + time * .16), 1);
}

bool fence(ivec2 cell, vec3 sun) {
  // In the panel only the sunset has one.
  if (header && (abs(float(cell.x) * pixel - sun.x) > 92. || sun.z != 0.)) return false;
  int every = int(round(16. * scale / pixel)), tall = int(round(11. * scale / pixel)), thick = max(1, int(round(2. * scale / pixel)));
  int up = int((ground.y + scale * crest(1, ((float(cell.x) + .5) * pixel - ground.x) / scale)) / pixel) - cell.y;
  if (up < 0 || up > tall) return false;
  int low = int(round(3.4 * scale / pixel)), high = int(round(7.4 * scale / pixel));
  return cell.x % every < thick || (up >= low && up < low + thick) || (up >= high && up < high + thick);
}

float star(ivec2 cell) {
  uint chance = uint(cell.y) * 4099u + uint(cell.x);
  chance = (chance ^ chance >> 15) * 0x9E3779B1u;
  chance = (chance ^ chance >> 13) * 0x85EBCA77u;
  chance ^= chance >> 16;
  return chance % 230u == 0u ? .35 + .6 * float((chance >> 9) % 100u) / 100. : 0.;
}

float stars(ivec2 cell, float count) {
  float level = 0.;
  ivec2 beside[5] = ivec2[](ivec2(0), ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
  if (header) {
    for (int i = 0; i < int(count); i++) {
      ivec2 away = abs(cell - ivec2(places[i].xy / pixel));
      if (away.x + away.y == 0) level = places[i].w;
      else if (away.x + away.y == 1 && places[i].z > 0.) level = places[i].w * .4;
    }
    return level * (.75 + .25 * sin(time + float(cell.x)));
  }
  for (int i = 0; i < 5; i++) {
    float here = star(cell + beside[i]);
    if (i == 0) level = here; else if (here > .85) level = max(level, here * .4);
  }
  return level * (.75 + .25 * sin(time * (.7 + fract(level * 37.)) + level * 80.));
}

bool isWords(vec2 p) {
  for (int i = 0; i < 4; i++) if (words[i].z > 0. && all(lessThan(abs(p - words[i].xy - words[i].zw / 2.), words[i].zw / 2. + 8.))) return true;
  return false;
}

void main() {
  ivec2 cell = ivec2(gl_FragCoord.x, cells.y - gl_FragCoord.y);
  vec2 p = (vec2(cell) + .5) * pixel, size = cells * pixel;
  float at = turn(cell);
  int hour = at < progress ? 0 : 1;
  vec2 light = lightAt(p, size, looks[hour], suns[hour]);
  float room = light.y < -1.5 && !header ? disc : room(p, size);
  if (fence(cell, suns[hour])) light = vec2(0, -1);
  float level = clamp(light.x * room * brightness, 0., 1.) * 8., whole = floor(level);
  int index = int(whole) + (level - whole > at ? 1 : 0);
  vec3 base = colors[hour * 9 + min(index, 8)];
  // No stars behind words, or behind the menu bar.
  if (light.y > 0. && (header || (light.x < .1 && p.y > 38. && !isWords(p)))) base = mix(base, colors[hour * 9 + 8], stars(cell, looks[hour].w) * brightness);
  color = vec4(base, 1);
}`

/** One graphics context draws every sky on the page, and each copies its own from it. */
class Painter {
  readonly canvas = document.createElement("canvas")
  private readonly gl: WebGL2RenderingContext
  private readonly at = new Map<string, WebGLUniformLocation | null>()
  private readonly program: WebGLProgram

  constructor() {
    const gl = this.canvas.getContext("webgl2", { alpha: false, antialias: false, depth: false })
    if (!gl) throw new Error("WebGL 2 isn't available")
    this.gl = gl
    this.program = gl.createProgram()
    for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]] as const) {
      const shader = gl.createShader(type)!
      gl.shaderSource(shader, source)
      gl.compileShader(shader)
      gl.attachShader(this.program, shader)
    }
    gl.linkProgram(this.program)
    if (!gl.getProgramParameter(this.program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(this.program) ?? "The sky didn't link")
    gl.useProgram(this.program)
  }

  private place(name: string) {
    if (!this.at.has(name)) this.at.set(name, this.gl.getUniformLocation(this.program, name))
    return this.at.get(name)!
  }

  paint(onto: CanvasRenderingContext2D, view: View, hours: [Hour, Hour], suns: [View["sun"], View["sun"]], isHeader: boolean, now: { time: number; brightness: number; progress: number }) {
    const { gl } = this
    const { width, height } = onto.canvas
    if (this.canvas.width < width) this.canvas.width = width
    if (this.canvas.height < height) this.canvas.height = height
    gl.viewport(0, 0, width, height)
    gl.uniform2f(this.place("cells"), width, height)
    gl.uniform1f(this.place("pixel"), view.pixel)
    gl.uniform1f(this.place("scale"), view.scale)
    gl.uniform1i(this.place("header"), isHeader ? 1 : 0)
    gl.uniform2fv(this.place("ground"), view.ground)
    gl.uniform1f(this.place("time"), now.time)
    gl.uniform1f(this.place("brightness"), now.brightness)
    gl.uniform1f(this.place("progress"), now.progress)
    gl.uniform1f(this.place("disc"), view.disc ?? 1)
    const words = new Float32Array(16)
    view.words.slice(0, 4).forEach((rect, index) => words.set(rect, index * 4))
    gl.uniform4fv(this.place("words"), words)
    gl.uniform3fv(this.place("colors"), hours.flatMap((hour) => looks[hour].colors.flatMap((hex) => [(hex >> 16) / 255, ((hex >> 8) & 255) / 255, (hex & 255) / 255])))
    gl.uniform4fv(this.place("looks"), hours.flatMap((hour) => [looks[hour].radius, looks[hour].spread, looks[hour].power, looks[hour].stars]))
    gl.uniform3fv(this.place("suns"), hours.flatMap((hour, index) => [...suns[index]!, hour === "night" ? 1 : hour === "dawn" ? -1 : 0]))
    gl.drawArrays(gl.TRIANGLES, 0, 3)
    onto.drawImage(this.canvas, 0, this.canvas.height - height, width, height, 0, 0, width, height)
  }
}

let painter: Painter | null | undefined
function shared() {
  if (painter === undefined) {
    try {
      painter = new Painter()
    } catch (error) {
      console.warn(error)
      painter = null
    }
  }
  return painter
}

export const still = matchMedia("(prefers-reduced-motion: reduce)")
const ease = (t: number) => 1 - (1 - Math.min(1, Math.max(0, t))) ** 3

/** A sky on a canvas. `view` says where everything is each time it's drawn. */
export class Sky {
  private hour: Hour
  private last: Hour | null = null
  private changed = -1e9
  private climbed = -1e9
  private low = 0
  private high = 0
  private readonly born = performance.now()
  private drawn = 0
  private isVisible = false
  private wanted = true

  constructor(
    private readonly canvas: HTMLCanvasElement,
    private readonly view: (hour: Hour, up: number) => View,
    private readonly options: { isHeader?: boolean; fade: number; rise: number },
    hour: Hour = "sunset",
  ) {
    this.hour = hour
    new IntersectionObserver(([entry]) => {
      this.isVisible = entry!.isIntersecting
      this.wanted = true
    }).observe(canvas)
    const frame = (now: number) => {
      requestAnimationFrame(frame)
      if (this.isVisible) this.draw(now)
    }
    requestAnimationFrame(frame)
  }

  /** `up` is how far the sun has come up at dawn, from 0 to 1. */
  show(hour: Hour, up = 0) {
    const now = performance.now()
    if (hour !== this.hour) {
      this.last = this.hour
      this.changed = now
      this.hour = hour
      this.low = this.high = up
    } else if (up !== this.high) {
      this.low = this.up(now)
      this.high = up
      this.climbed = now
    }
    this.wanted = true
  }

  /** Something moved, like the page under it. */
  redraw() {
    this.wanted = true
  }

  private up(now: number) {
    return this.low + (this.high - this.low) * (still.matches ? 1 : ease((now - this.climbed) / this.options.rise))
  }

  private draw(now: number) {
    const part = (start: number, length: number) => (still.matches ? 1 : ease((now - start) / length))
    const progress = part(this.changed, this.options.fade)
    const brightness = part(this.born, 1400)
    const isQuick = Math.min(progress, brightness, part(this.climbed, this.options.rise)) < 1
    // Clouds and stars move twelve times a second, as they do in the app.
    if (!this.wanted && !isQuick && (still.matches || now - this.drawn < 83)) return
    this.drawn = now
    this.wanted = false
    if (progress >= 1) this.last = null

    const view = this.view(this.hour, this.up(now))
    const columns = Math.ceil(view.width / view.pixel), rows = Math.ceil(view.height / view.pixel)
    if (columns < 1 || rows < 1) return
    if (this.canvas.width !== columns || this.canvas.height !== rows) {
      this.canvas.width = columns
      this.canvas.height = rows
    }
    const last = this.last ?? this.hour
    const suns: [View["sun"], View["sun"]] = [view.sun, this.last ? this.view(this.last, 1).sun : view.sun]
    shared()?.paint(this.canvas.getContext("2d", { alpha: false })!, view, [this.hour, last], suns, this.options.isHeader ?? false, {
      time: still.matches ? 0 : now / 1000,
      brightness,
      progress: this.last ? progress : 1,
    })
  }
}

/** The app's main button: dusk, and at the right end the last of the sun. */
export function fillWithEvening(button: HTMLElement) {
  const colors = [0x5a1b45, 0x8f2638, 0xbc341a, 0xd63e0f, 0xff5214, 0xff8a24]
  const paint = () => {
    const columns = Math.ceil(button.offsetWidth / 2), rows = Math.ceil(button.offsetHeight / 2)
    if (!columns || !rows) return
    const canvas = document.createElement("canvas")
    canvas.width = columns
    canvas.height = rows
    const context = canvas.getContext("2d")!
    const end = parseFloat(getComputedStyle(button).paddingRight) || 13
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < columns; x++) {
        const near = Math.min(1, Math.max(0, 1 - (2 * (columns - x - 0.5)) / end))
        const light = 0.06 + 0.54 * ((x + 0.5) / columns) ** 0.55 + 0.4 * near * near * (3 - 2 * near)
        const level = Math.min(1, light) * 5, whole = Math.floor(level)
        context.fillStyle = "#" + colors[Math.min(5, whole + (level - whole > turn(x, y) ? 1 : 0))]!.toString(16).padStart(6, "0")
        context.fillRect(x, y, 1, 1)
      }
    }
    button.style.backgroundImage = `url(${canvas.toDataURL()})`
  }
  new ResizeObserver(paint).observe(button)
}

function turn(column: number, row: number) {
  let value = 0
  for (let bit = 0; bit < 3; bit++) value = (value << 2) | ((((column ^ row) >> bit) & 1) << 1) | ((row >> bit) & 1)
  return (value + 0.5) / 64
}
