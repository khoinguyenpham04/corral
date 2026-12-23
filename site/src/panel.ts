// A working copy of Corral's panel with made-up worktrees in it. Sizes are in tenths of a gigabyte,
// so they add up.

import { fillWithEvening, Sky, still, type Hour } from "./sky"

type Item = { id: string; title: string; icon: string; size: number; port?: number; working?: boolean; idle?: string; sleeps?: boolean }
type Running = { name: string; from: string; items: Item[]; leaked?: boolean }
type Idle = { id: string; name: string; repo: string; size: number; why?: string; saves?: string }

const running: Running[] = [
  {
    name: "storefront", from: "main", items: [
      { id: "vite", title: "vite dev", icon: "globe", size: 17, port: 5173 },
      { id: "gift", title: "Gift card page", icon: "claude", size: 5, working: true },
      { id: "search", title: "Review search filters", icon: "codex", size: 6, idle: "Idle 23 min" },
      { id: "audit", title: "Audit empty states", icon: "opencode", size: 4, idle: "Idle 33 h", sleeps: true },
      { id: "email", title: "Welcome email copy", icon: "claude", size: 2, idle: "Idle 2 h", sleeps: true },
    ],
  },
  {
    name: "dark-mode", from: "storefront", items: [
      { id: "dark", title: "vite dev", icon: "globe", size: 21, port: 5174 },
      { id: "colors", title: "Dark mode colors", icon: "claude", size: 7, working: true },
    ],
  },
  { name: "landing-page", from: "Leaked server", leaked: true, items: [{ id: "astro", title: "astro dev", icon: "globe", size: 23, port: 4323 }] },
  {
    name: "checkout-flow", from: "storefront", items: [
      { id: "vitest", title: "vitest --watch", icon: "hammer", size: 14 },
      { id: "checkout", title: "One-page checkout", icon: "claude", size: 6, idle: "Idle 5 h", sleeps: true },
    ],
  },
  {
    name: "team-invites", from: "dashboard", items: [
      { id: "next", title: "next dev", icon: "globe", size: 11, port: 3000 },
      { id: "invites", title: "Invite email links", icon: "codex", size: 6, idle: "Idle 4 h", sleeps: true },
    ],
  },
]

const finished: Idle[] = [
  { id: "cart", name: "Keep the cart after a reload", repo: "storefront", size: 18 },
  { id: "flaky", name: "Fix flaky signup test", repo: "dashboard", size: 15 },
  { id: "drawer", name: "Animate the cart drawer", repo: "storefront", size: 8, saves: "Saves 3 files" },
  { id: "reviews", name: "Customer reviews", repo: "storefront", size: 3 },
  { id: "calendar", name: "Calendar week view", repo: "dashboard", size: 2, saves: "Saves 1 file" },
]

const unfinished: Idle[] = [
  { id: "products", name: "Product search index", repo: "storefront", size: 17, why: "3 commits not in main" },
  { id: "sizes", name: "Size guide", repo: "storefront", size: 12, why: "2 uncommitted files" },
  { id: "rss", name: "RSS feed", repo: "landing-page", size: 5, why: "40 uncommitted files" },
]

const idle = [...finished, ...unfinished]
const agents = running.flatMap((worktree) => worktree.items).filter((item) => item.sleeps)

type State = {
  page: "memory" | "disk" | "review" | "moving"
  open: Set<string>
  asleep: Set<string>
  isStopped: boolean
  /** The button that's asking whether you're sure. */
  asks: string | null
  chosen: Set<string>
  moved: Set<string>
  /** What just happened, and what brings it back. */
  said: { text: string; undo: () => void } | null
}

/** Where the page's story has got to. */
export type Stage = "start" | "inside" | "asleep" | "disk" | "review" | `moved ${number}`

const gb = (tenths: number) => (tenths / 10).toFixed(1) + " GB"
const sum = (items: { size: number }[]) => items.reduce((total, item) => total + item.size, 0)
const count = (n: number, one: string) => `${n} ${one}${n === 1 ? "" : "s"}`

const icon = (name: string) =>
  ["claude", "codex", "opencode"].includes(name)
    ? `<span class="icon"><img src="/${name}.png" alt="" width="20" height="20"></span>`
    : `<svg class="icon ${name}" aria-hidden="true"><use href="#${name}"/></svg>`
const fold = (key: string, inside: string, className = "") => `<div class="fold ${className}" data-fold="${key}"><div>${inside}</div></div>`
const check = (id: string, name: string) => `<button class="check" role="checkbox" data-do="choose" data-id="${id}" aria-label="${name}"><svg aria-hidden="true"><use href="#tick"/></svg></button>`

const itemRow = (item: Item) => fold(`item ${item.id}`, `
  <div class="item">
    ${icon(item.icon)}<span class="name">${item.title}</span>
    ${item.port ? `<span class="port">:${item.port}</span>` : ""}
    ${item.working ? `<span class="aside"><svg class="spark" aria-hidden="true"><use href="#star"/></svg>Working</span>` : ""}
    ${item.idle ? `<span class="aside">${item.idle}</span>` : ""}
    ${item.sleeps ? `<button class="small round" data-do="sleep" data-id="${item.id}" aria-label="Put “${item.title}” to sleep"><svg class="moon" aria-hidden="true"><use href="#moon"/></svg></button>` : `<i class="slot"></i>`}
    <span class="size">${gb(item.size)}</span>
  </div>`)

const runningRow = (worktree: Running) => {
  const port = worktree.items.find((item) => item.port)?.port
  return fold(`worktree ${worktree.name}`, `
  <div class="row">
    <button class="open" data-do="open" data-id="${worktree.name}" aria-label="${worktree.name}"><svg class="chevron" aria-hidden="true"><use href="#chevron"/></svg></button>
    <span class="lines"><b>${worktree.name}${worktree.items.some((item) => item.working) ? `<svg class="spark" aria-hidden="true"><use href="#star"/></svg>` : ""}</b><small${worktree.leaked ? ` class="leaked"` : ""}>${worktree.from}</small></span>
    ${worktree.leaked ? `<button class="small stop" data-do="stop" data-id="row">Stop</button>` : ""}
    ${worktree.items.some((item) => item.sleeps) ? `<button class="small sleep" data-do="sleep" data-id="${worktree.name}"><svg class="moon" aria-hidden="true"><use href="#moon"/></svg><span></span></button>` : ""}
    <span class="lines end"><b data-size="${worktree.name}"></b>${port ? `<small class="port">:${port}</small>` : ""}</span>
  </div>
  ${fold(`inside ${worktree.name}`, worktree.items.map(itemRow).join(""), "inside")}`)
}

const idleRow = (page: string) => (worktree: Idle) => fold(`${page} ${worktree.id}`, `
  <div class="row">
    ${page === "moving" ? `<i class="check none"></i>` : check(worktree.id, worktree.name)}
    <span class="lines"><b>${worktree.name}</b><small>${worktree.repo}</small></span>
    <span class="lines end"><b>${gb(worktree.size)}</b><small>${page === "review" ? worktree.saves ?? "" : page === "disk" ? worktree.why ?? "" : `<span data-moving="${worktree.id}">Moving…</span>`}</small></span>
  </div>`)

const markup = `
<canvas class="head-sky" aria-hidden="true"></canvas>
<header>
  <svg class="spark" aria-hidden="true"><use href="#star"/></svg><svg class="word" role="img" aria-label="Corral"><use href="#word"/></svg>
  <div class="tabs" role="tablist"><i></i><button role="tab" data-do="tab" data-id="memory">Memory</button><button role="tab" data-do="tab" data-id="disk">Disk</button></div>
  <p class="figure"><span class="number" aria-live="off"></span><span class="unit">GB</span> <span class="of"></span></p>
</header>
<div class="pages">
  <div data-page="memory">
    ${running.map(runningRow).join("")}
    ${fold("sleeping", `<div class="row single"><button class="open" data-do="open" data-id="sleeping" aria-label="Sleeping agents"><svg class="chevron" aria-hidden="true"><use href="#chevron"/></svg></button><b>Sleeping agents</b></div>
      ${fold("inside sleeping", agents.map((item) => fold(`sleeper ${item.id}`, `<div class="item">${icon(item.icon)}<span class="name">${item.title}</span><button class="small wake" data-do="wake" data-id="${item.id}">Wake</button></div>`)).join(""), "inside")}`, "group")}
  </div>
  <div data-page="disk">
    ${fold("finished", `<h3>Finished</h3>${finished.map(idleRow("disk")).join("")}<div class="gap"></div>`)}
    ${fold("unfinished", `<h3>Unfinished</h3>${unfinished.map(idleRow("disk")).join("")}`)}
  </div>
  <div data-page="review">${idle.map(idleRow("review")).join("")}</div>
  <div data-page="moving">${idle.map(idleRow("moving")).join("")}</div>
</div>
<footer>
  <div data-foot="memory"><button class="wide stop" data-do="stop" data-id="foot"><span></span> <span class="amount">${gb(23)}</span></button><button class="wide evening" data-do="sleep" data-id="all"><span></span> <span class="amount"></span></button></div>
  <div data-foot="disk"><button class="evening own" data-do="review"><span></span> <span class="amount"></span></button></div>
  <div data-foot="review"><button class="wide" data-do="tab" data-id="disk">Cancel</button><button class="wide evening" data-do="move"><span></span></button></div>
  <div data-foot="moving"><span class="quiet"></span></div>
  <div data-foot="said"><span class="said" role="status"></span><button data-do="undo">Undo</button><button class="close" data-do="dismiss" aria-label="Dismiss"><svg aria-hidden="true"><use href="#cross"/></svg></button></div>
</footer>`

export class Panel {
  private state: State = fresh()
  private readonly sky: Sky
  private timer = 0
  private shown: State["page"] | null = null
  private number = 0
  private counting = 0
  /** Called after anything changes. */
  onChange = () => {}

  constructor(readonly root: HTMLElement) {
    root.innerHTML = markup
    root.querySelectorAll<HTMLElement>(".evening").forEach(fillWithEvening)
    // Where the app puts them, in its header: 384 by 118.
    this.sky = new Sky(
      root.querySelector("canvas")!,
      (hour, up) => {
        const sun: [number, number] = hour === "sunset" ? [300, 78] : hour === "night" ? [284, 58] : [276, 86 - 28 * up]
        const horizon = hour === "sunset" ? 0 : hour === "night" ? 9 : 28 * up - 21
        const figure = this.part(".figure")
        return { width: 384, height: 118, pixel: 2, scale: 1, sun, ground: [sun[0], sun[1] + horizon], words: [[18, 72, figure.offsetWidth, 20]] }
      },
      { isHeader: true, fade: 450, rise: 700 },
    )
    root.addEventListener("click", (event) => {
      const button = (event.target as Element).closest<HTMLElement>("[data-do]")
      const row = (event.target as Element).closest(".row")
      // The whole row opens, or is chosen.
      const target = button ?? row?.querySelector<HTMLElement>(".open, .check[data-do]")
      if (target) this.press(target.dataset.do!, target.dataset.id ?? "")
    })
    this.update()
  }

  get hour(): Hour {
    if (this.state.moved.size) return "dawn"
    return this.state.page === "memory" && !this.state.asleep.size ? "sunset" : "night"
  }

  /** How far the sun has come up. */
  get up() {
    return this.state.moved.size / Math.max(1, this.state.moved.size + this.leaving.length)
  }

  private get leaving() {
    return idle.filter((worktree) => this.state.chosen.has(worktree.id) && !this.state.moved.has(worktree.id))
  }

  private part<T extends HTMLElement = HTMLElement>(selector: string) {
    return this.root.querySelector<T>(selector)!
  }

  /** Goes where the page's story is. */
  go(stage: Stage) {
    clearTimeout(this.timer)
    const state = (this.state = fresh())
    if (stage === "inside") state.open.add("storefront")
    if (stage === "asleep") {
      agents.forEach((agent) => state.asleep.add(agent.id))
      state.open.add("sleeping")
      this.saySlept(agents)
    }
    if (stage === "disk" || stage === "review") state.page = stage
    if (stage.startsWith("moved")) {
      state.page = "moving"
      finished.slice(0, Number(stage.slice(6))).forEach((worktree) => state.moved.add(worktree.id))
      if (!this.leaving.length) this.finish()
    }
    this.update()
  }

  private press(what: string, id: string) {
    const { state } = this
    if (state.asks && !(what === "stop" && state.asks === id)) state.asks = null
    switch (what) {
      case "tab":
        if (state.page === "moving") break
        state.page = id as "memory" | "disk"
        state.said = null
        break
      case "open":
        state.open.has(id) ? state.open.delete(id) : state.open.add(id)
        break
      case "sleep": {
        const from = running.find((worktree) => worktree.name === id)?.items ?? agents
        const going = from.filter((item) => item.sleeps && !state.asleep.has(item.id) && (id === "all" || from !== agents || item.id === id))
        going.forEach((item) => state.asleep.add(item.id))
        this.saySlept(going)
        break
      }
      case "wake":
        state.asleep.delete(id)
        state.said = null
        break
      case "stop":
        // Stopping takes two clicks.
        if (state.asks !== id) state.asks = id
        else {
          state.isStopped = true
          state.asks = null
          state.said = null
        }
        break
      case "choose":
        state.chosen.has(id) ? state.chosen.delete(id) : state.chosen.add(id)
        if (state.page === "review" && !this.leaving.length) state.page = "disk"
        state.said = null
        break
      case "review":
        state.page = "review"
        break
      case "move":
        state.page = "moving"
        this.timer = window.setTimeout(() => this.moveNext(), 650)
        break
      case "undo":
        state.said?.undo()
        state.said = null
        break
      case "dismiss":
        state.said = null
    }
    this.update()
  }

  private saySlept(items: Item[]) {
    this.state.said = {
      text: `Put ${count(items.length, "agent")} to sleep and freed ${gb(sum(items))}`,
      undo: () => items.forEach((item) => this.state.asleep.delete(item.id)),
    }
  }

  private moveNext() {
    const next = this.leaving[0]
    if (next) this.state.moved.add(next.id)
    if (this.leaving.length) this.timer = window.setTimeout(() => this.moveNext(), 650)
    else this.finish()
    this.update()
  }

  private finish() {
    this.state.page = "disk"
    this.state.said = {
      text: `Moved ${count(this.state.moved.size, "worktree")} to the Trash`,
      undo: () => this.state.moved.clear(),
    }
  }

  private fold(key: string, isOpen: boolean) {
    const element = this.part(`[data-fold="${key}"]`)
    element.toggleAttribute("data-open", isOpen)
    element.inert = !isOpen
  }

  private update() {
    const { state, root } = this
    const before = root.offsetHeight
    const isDisk = state.page !== "memory"

    // Memory
    const isHere = (item: Item) => !state.asleep.has(item.id)
    let total = 0
    for (const worktree of running) {
      const here = worktree.items.filter(isHere), sleepy = here.filter((item) => item.sleeps)
      const isShown = here.length > 0 && !(worktree.leaked && state.isStopped)
      if (isShown) {
        total += sum(here)
        this.part(`[data-size="${worktree.name}"]`).textContent = gb(sum(here))
      }
      this.fold(`worktree ${worktree.name}`, isShown)
      this.fold(`inside ${worktree.name}`, state.open.has(worktree.name))
      this.part(`.open[data-id="${worktree.name}"]`).setAttribute("aria-expanded", String(state.open.has(worktree.name)))
      worktree.items.forEach((item) => this.fold(`item ${item.id}`, isHere(item)))
      const sleep = root.querySelector<HTMLElement>(`.sleep[data-id="${worktree.name}"]`)
      if (sleep) {
        sleep.classList.toggle("gone", !sleepy.length)
        sleep.inert = !sleepy.length
        if (sleepy.length) sleep.querySelector("span")!.textContent = String(sleepy.length)
        sleep.setAttribute("aria-label", `Put ${count(sleepy.length, "agent")} in ${worktree.name} to sleep`)
      }
    }
    this.fold("sleeping", state.asleep.size > 0)
    this.fold("inside sleeping", state.open.has("sleeping"))
    this.part(`.open[data-id="sleeping"]`).setAttribute("aria-expanded", String(state.open.has("sleeping")))
    agents.forEach((agent) => this.fold(`sleeper ${agent.id}`, state.asleep.has(agent.id)))

    // Disk
    const isLeft = (worktree: Idle) => !state.moved.has(worktree.id)
    const leaving = this.leaving
    for (const worktree of idle) {
      this.fold(`disk ${worktree.id}`, isLeft(worktree))
      this.fold(`review ${worktree.id}`, leaving.includes(worktree))
      this.fold(`moving ${worktree.id}`, leaving.includes(worktree))
      this.part(`[data-moving="${worktree.id}"]`).hidden = leaving[0] !== worktree
    }
    root.querySelectorAll(".check[data-id]").forEach((box) => box.setAttribute("aria-checked", String(state.chosen.has((box as HTMLElement).dataset.id!))))
    this.fold("finished", finished.some(isLeft))
    this.fold("unfinished", unfinished.some(isLeft))

    // The header
    root.querySelectorAll<HTMLElement>("[role=tab]").forEach((tab) => tab.setAttribute("aria-selected", String(tab.dataset.id === (isDisk ? "disk" : "memory"))))
    this.part(".tabs").toggleAttribute("data-disk", isDisk)
    this.part(".of").textContent = { memory: "in worktrees", disk: "in idle worktrees", review: "selected", moving: "left to move" }[state.page]
    this.countTo({ memory: total, disk: sum(idle.filter(isLeft)), review: sum(leaving), moving: sum(leaving) }[state.page])

    // The footer
    const awake = agents.filter(isHere)
    const foot = state.said ? "said" : state.page
    const say = (selector: string, text: string, amount?: number) => {
      this.part(`${selector} span`).textContent = text
      if (amount !== undefined) this.part(`${selector} .amount`).textContent = gb(amount)
    }
    if (awake.length) say(`[data-foot=memory] .evening`, `Put ${awake.length} to sleep`, sum(awake))
    if (leaving.length) {
      say(`[data-foot=disk] .evening`, `Review ${count(leaving.length, "worktree")}`, sum(leaving))
      say(`[data-foot=review] .evening`, `Move ${leaving.length} to Trash`)
      const all = leaving.length + state.moved.size
      this.part(".quiet").textContent = `Moving ${state.moved.size + 1} of ${all}`
    }
    if (state.said) this.part(".said").textContent = state.said.text
    for (const id of ["row", "foot"]) {
      const button = this.part(`.stop[data-id=${id}]`), asks = state.asks === id
      button.classList.toggle("asks", asks)
      button.firstChild!.textContent = id === "row" ? (asks ? "Stop?" : "Stop") : asks ? "Stop 1 leaked?" : "Stop 1 leaked"
    }
    this.part(`.stop[data-id=foot]`).hidden = state.isStopped
    this.part(`[data-foot=memory] .evening`).hidden = !awake.length
    const isEmpty = foot === "memory" ? state.isStopped && !awake.length : foot === "disk" && !leaving.length
    root.querySelectorAll<HTMLElement>("[data-foot]").forEach((part) => (part.hidden = part.dataset.foot !== foot))
    this.part("footer").hidden = isEmpty

    // A page takes another's place, and the panel's height follows.
    root.querySelectorAll<HTMLElement>("[data-page]").forEach((page) => (page.hidden = page.dataset.page !== state.page))
    if (this.shown !== state.page) {
      const isBack = state.page === "memory" || (state.page === "disk" && this.shown !== "memory")
      if (this.shown && !still.matches) {
        root.animate([{ height: `${before}px` }, { height: `${root.offsetHeight}px` }], { duration: 340, easing: "cubic-bezier(.2,.9,.25,1)" })
        this.part(`[data-page=${state.page}]`).animate([{ opacity: 0, translate: `${isBack ? -14 : 14}px` }, {}], { duration: 200, easing: "ease-out" })
      }
      this.shown = state.page
    }
    this.sky.show(this.hour, this.up)
    this.onChange()
  }

  private countTo(size: number) {
    const from = this.number, start = performance.now()
    const node = this.part(".number")
    cancelAnimationFrame(this.counting)
    this.number = size
    const step = (now: number) => {
      const t = still.matches || !from ? 1 : Math.min(1, Math.max(0, (now - start) / 420))
      node.textContent = ((from + (size - from) * (1 - (1 - t) ** 3)) / 10).toFixed(1)
      if (t < 1) this.counting = requestAnimationFrame(step)
    }
    step(start)
  }
}

function fresh(): State {
  return { page: "memory", open: new Set(), asleep: new Set(), isStopped: false, asks: null, chosen: new Set(finished.map((worktree) => worktree.id)), moved: new Set(), said: null }
}
