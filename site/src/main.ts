import { Panel, type Stage } from "./panel"
import { fillWithEvening, Sky, still, type Hour, type Words } from "./sky"

const all = <T extends HTMLElement>(selector: string) => [...document.querySelectorAll<T>(selector)]
const one = <T extends HTMLElement>(selector: string) => document.querySelector<T>(selector)!
const between = (low: number, high: number, x: number) => Math.min(1, Math.max(0, (x - low) / (high - low)))

/** Wide enough for the panel to hang from the menu bar beside the words. Otherwise every part of the
    page has a panel of its own. */
const wide = matchMedia("(min-width: 1000px)")
const sections = all("[data-stage]")
const words = all("[data-words]")
const icon = one<HTMLButtonElement>("#icon")

const hanging = new Panel(one("#panel"))
const own = all("[data-panel]").map((root) => {
  const panel = new Panel(root)
  panel.go(root.dataset.panel as Stage)
  return { root, panel }
})
all("[data-words] .evening").forEach(fillWithEvening)

// The page's sky follows the panel: sunset, night when agents sleep, and the sun comes up as
// worktrees go.

let hour: Hour = "sunset"
let up = 0
let morning = 0

const sky = new Sky(
  one<HTMLCanvasElement>("#sky"),
  (hour, up) => {
    const width = innerWidth, height = innerHeight, isWide = wide.matches
    const scale = Math.min(5, Math.max(2.4, width / 310))
    const ground = height * (isWide ? 0.8 : 0.86)
    // The sun sinks as you scroll away from the top.
    const set = between(0, height * 1.5, scrollY)
    let lift = hour === "sunset" ? 13 - 26 * set : hour === "night" ? (isWide ? 62 : 40) : -14 + 42 * up
    if (hour === "dawn" && morning) {
      // At the end it comes up under the words, as far as there's room.
      const end = words.at(-1)!.getBoundingClientRect().bottom - sections.at(-1)!.getBoundingClientRect().top
      lift += (Math.min(28, (ground - end) / scale - 20) - lift) * morning
    }
    const side = width * (isWide ? 0.56 : 0.72)
    const x = side + (width / 2 - side) * (hour === "dawn" ? morning : 0), y = ground - lift * scale
    const near = words.map((block) => block.getBoundingClientRect()).filter((rect) => rect.bottom > -90 && rect.top < height + 90)
    const gap = Math.min(...near.map((rect) => Math.hypot(Math.max(rect.left - x, x - rect.right, 0), Math.max(rect.top - y, y - rect.bottom, 0)))) - 21 * scale
    return {
      width, height, scale,
      pixel: isWide ? 4 : 3,
      sun: [x, y],
      ground: [side, ground],
      words: near.map((rect): Words => [rect.x, rect.y, rect.width, rect.height]),
      disc: 0.25 + 0.75 * between(-60, 0, gap),
    }
  },
  { fade: 1100, rise: 1100 },
)

function follow() {
  const panel = wide.matches ? hanging : nearest()
  const isMorning = section === sections.at(-1)
  hour = isMorning ? "dawn" : panel.hour
  up = isMorning ? 1 : panel.up
  sky.show(hour, up)
}

/** The panel that's closest to the middle of a small screen. */
function nearest() {
  const away = (root: HTMLElement) => {
    const rect = root.getBoundingClientRect()
    return Math.abs(rect.top + rect.height / 2 - innerHeight / 2)
  }
  return own.reduce((best, next) => (away(next.root) < away(best.root) ? next : best)).panel
}

hanging.onChange = follow
own.forEach(({ panel }) => (panel.onChange = follow))

// The panel goes where the page is. It only moves when the page gets somewhere new, so what you do
// in it stays until then.

let section = sections[0]!
let stage: Stage | "morning" | null = null

function read() {
  const middle = innerHeight * 0.6
  section = sections.findLast((part) => part.getBoundingClientRect().top < middle) ?? sections[0]!
  const last = sections.at(-1)!.getBoundingClientRect().top
  morning = 1 - between(0, innerHeight * 0.6, last)

  let next = section.dataset.stage as Stage | "morning"
  if (next === "disk") {
    const rect = section.getBoundingClientRect()
    const gone = between(middle, middle - rect.height, rect.top)
    if (gone > 0.42) next = `moved ${Math.min(5, Math.floor((gone - 0.42) / 0.09))}`
    else if (gone > 0.24) next = "review"
  }
  if (next !== stage) {
    stage = next
    if (next === "morning") hanging.go("moved 5")
    else hanging.go(next)
    open(next !== "morning")
  }
  follow()
  sky.redraw()
}

function open(isOpen: boolean) {
  hanging.root.toggleAttribute("data-open", isOpen)
  hanging.root.inert = !isOpen
  icon.setAttribute("aria-expanded", String(isOpen))
}

/** Short windows get a smaller panel, so all of it fits under the menu bar. So do narrow ones. */
function fit() {
  hanging.root.style.zoom = String(Math.min(1, Math.max(0.7, (innerHeight - 60) / 640)))
  for (const { root } of own) root.style.zoom = String(Math.min(1, (innerWidth - 32) / 384))
  read()
}

icon.addEventListener("click", () => open(icon.getAttribute("aria-expanded") !== "true"))
addEventListener("scroll", read, { passive: true })
addEventListener("resize", fit)
fit()
if (!still.matches) hanging.root.animate([{ opacity: 0, scale: 0.96 }, {}], { duration: 380, delay: 450, fill: "backwards", easing: "cubic-bezier(.2,.9,.25,1)" })

// Getting it

for (const button of all(".command")) {
  const label = button.querySelector("span")!
  let timer = 0
  button.addEventListener("click", async () => {
    await navigator.clipboard.writeText(button.querySelector("code")!.textContent!)
    label.textContent = "Copied"
    clearTimeout(timer)
    timer = window.setTimeout(() => (label.textContent = "Copy"), 2000)
  })
}
// Corral isn't notarized, so macOS stops a copy that a browser downloaded.
for (const link of all(".wide-only .download")) {
  link.addEventListener("click", () => {
    link.closest(".note")!.innerHTML = `<p>macOS will say it can’t verify Corral. Click Done, then <a href="x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security">open Privacy &amp; Security</a>, scroll down and click Open Anyway. The command above skips this.</p>`
  })
}

const clock = one("#clock")
const tick = () => {
  const now = new Date()
  const day = now.toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric" }).replace(",", "")
  clock.textContent = `${day}  ${now.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}`
  setTimeout(tick, 60_000 - (now.getTime() % 60_000))
}
tick()
