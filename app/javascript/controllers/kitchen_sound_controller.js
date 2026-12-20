import { Controller } from "@hotwired/stimulus"

const STORAGE_KEY = "kitchenSound"
const NOTES = [[880, 0], [1174.66, 0.18], [880, 0.5], [1174.66, 0.68]] // pitch, start

// Kept for as long as the page stays open: every redraw replaces the controller.
let audio = null
let known = null

// Chimes when an order the screen has not shown before appears, or one comes back
// edited. Browsers keep a page silent until it is touched once, so the icon shows
// what is really the case: crossed out while no sound can be heard.
export default class extends Controller {
  static targets = ["on", "off"]

  connect() {
    this.unlock = this.unlock.bind(this)
    this.paint = this.paint.bind(this)
    audio ||= window.AudioContext ? new AudioContext() : null
    audio?.addEventListener("statechange", this.paint)
    document.addEventListener("pointerup", this.unlock)
    this.paint()
    this.announce()
  }

  disconnect() {
    audio?.removeEventListener("statechange", this.paint)
    document.removeEventListener("pointerup", this.unlock)
  }

  toggle() {
    // The press itself may be the touch that lets sound through: then it means
    // "on", as the icon it was made on was crossed out.
    const turnOn = !this.wanted || this.wasSilent || audio?.state !== "running"
    this.wasSilent = false
    localStorage.setItem(STORAGE_KEY, turnOn ? "on" : "off")
    if (turnOn) this.chime()
    this.paint()
  }

  // Any touch on the screen will do, so pressing Start is enough.
  unlock({ target }) {
    if (!audio || audio.state === "running") return

    this.wasSilent = this.element.contains(target)
    audio.resume()
  }

  announce() {
    const keys = [...document.querySelectorAll("[data-kitchen-order-key]")].map((card) => card.dataset.kitchenOrderKey)
    const isNew = known && keys.some((key) => !known.has(key))
    known = new Set([...(known || []), ...keys])
    if (isNew && this.wanted) this.chime()
  }

  async chime() {
    if (!audio) return
    // Not awaited forever: a silent page would play a pile of old chimes at the first touch.
    if (audio.state !== "running") await Promise.race([audio.resume(), new Promise((done) => setTimeout(done, 500))])
    if (audio.state !== "running") return

    NOTES.forEach(([pitch, start]) => {
      const at = audio.currentTime + start
      const note = audio.createOscillator()
      const volume = audio.createGain()
      note.type = "triangle"
      note.frequency.value = pitch
      volume.gain.setValueAtTime(0.0001, at)
      volume.gain.exponentialRampToValueAtTime(0.6, at + 0.02)
      volume.gain.exponentialRampToValueAtTime(0.0001, at + 0.45)
      note.connect(volume).connect(audio.destination)
      note.start(at)
      note.stop(at + 0.5)
    })
  }

  paint() {
    const audible = this.wanted && audio?.state === "running"
    // SVG elements have no .hidden property, only the attribute.
    this.onTarget.toggleAttribute("hidden", !audible)
    this.offTarget.toggleAttribute("hidden", audible)
    this.element.setAttribute("aria-pressed", String(audible))
  }

  get wanted() {
    return localStorage.getItem(STORAGE_KEY) !== "off"
  }
}
