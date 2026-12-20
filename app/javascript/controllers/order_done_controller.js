import { Controller } from "@hotwired/stimulus"

const CELEBRATION_MS = 1300
const COLOURS = ["#34d399", "#fbbf24", "#60a5fa", "#f472b6", "#ffffff"]

// Turbo ignores a live refresh while a redraw is waiting. Kept here, not on the
// controller, because the redraw replaces the controller.
let missedRefresh = false

// Celebrates an order the moment Ready is pressed, then lets the page drop it.
// The press is saved straight away: only the redraw waits for the animation, so a
// refresh caused by another order cannot cut it short and nothing depends on it.
export default class extends Controller {
  connect() {
    this.endsAt = 0
    this.holdRender = this.holdRender.bind(this)
    this.noteRefresh = this.noteRefresh.bind(this)
    this.catchUp = this.catchUp.bind(this)
    document.addEventListener("turbo:before-render", this.holdRender)
    document.addEventListener("turbo:before-stream-render", this.noteRefresh)
    document.addEventListener("turbo:load", this.catchUp)
  }

  disconnect() {
    document.removeEventListener("turbo:before-render", this.holdRender)
    document.removeEventListener("turbo:before-stream-render", this.noteRefresh)
    document.removeEventListener("turbo:load", this.catchUp)
  }

  // turbo:submit-start from the Ready button's form
  start({ target: form }) {
    const card = this.cardOf(form)
    if (!card) return

    this.endsAt = Date.now() + CELEBRATION_MS
    card.dataset.celebrating = "true"
    card.style.position = "relative"
    card.append(this.tick())
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return

    this.burst(card)
    card.animate(
      [
        { transform: "scale(1)", opacity: 1 },
        { transform: "scale(1.03)", opacity: 1, offset: 0.15 },
        { transform: "scale(1)", opacity: 1, offset: 0.3 },
        { transform: "scale(1)", opacity: 1, offset: 0.75 },
        { transform: "scale(0.9)", opacity: 0 }
      ],
      { duration: CELEBRATION_MS, easing: "ease-in-out", fill: "forwards" }
    )
  }

  // turbo:submit-end: the press was not saved, so the order is not done.
  end({ target: form, detail }) {
    const card = this.cardOf(form)
    if (!card || detail.success) return

    this.endsAt = 0
    card.getAnimations({ subtree: true }).forEach((animation) => animation.cancel())
    card.querySelectorAll("[data-order-done]").forEach((element) => element.remove())
    delete card.dataset.celebrating
  }

  holdRender(event) {
    if (Date.now() >= this.endsAt) return

    event.preventDefault()
    // Looked at again each time: a second order may be finished during the wait.
    const resume = () => {
      const left = this.endsAt - Date.now()
      left > 0 ? setTimeout(resume, left) : event.detail.resume()
    }
    resume()
  }

  // A new order may land mid-celebration: redraw once more so it is not missed.
  noteRefresh({ target }) {
    if (target.getAttribute("action") === "refresh" && Date.now() < this.endsAt) missedRefresh = true
  }

  catchUp() {
    if (!missedRefresh) return

    missedRefresh = false
    window.Turbo.visit(window.location.href, { action: "replace" })
  }

  cardOf(form) {
    return form.matches("[data-order-done-form]") ? form.closest("article") : null
  }

  // The green cover with a tick, over the whole card.
  tick() {
    const cover = document.createElement("div")
    cover.dataset.orderDone = "cover"
    cover.setAttribute("aria-hidden", "true")
    Object.assign(cover.style, {
      position: "absolute", inset: 0, display: "flex", alignItems: "center", justifyContent: "center",
      borderRadius: "inherit", background: "rgba(4, 120, 87, 0.94)"
    })
    cover.innerHTML = `<svg viewBox="0 0 24 24" width="88" height="88" fill="none" stroke="#fff" stroke-width="2.5"
      stroke-linecap="round" stroke-linejoin="round"><path pathLength="1" stroke-dasharray="1" d="M5 13l4.5 4.5L19 7"/></svg>`
    if (!window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      cover.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 160 })
      cover.querySelector("path").animate([{ strokeDashoffset: 1 }, { strokeDashoffset: 0 }],
        { duration: 350, delay: 100, easing: "ease-out", fill: "backwards" })
    }
    return cover
  }

  burst(card) {
    for (let i = 0; i < 28; i++) {
      const piece = document.createElement("span")
      piece.dataset.orderDone = "confetti"
      piece.setAttribute("aria-hidden", "true")
      Object.assign(piece.style, {
        position: "absolute", left: "50%", top: "50%", width: "10px", height: "6px", borderRadius: "2px",
        background: COLOURS[i % COLOURS.length], pointerEvents: "none", zIndex: 10, opacity: 0
      })
      const angle = (i / 28) * 2 * Math.PI
      const reach = 90 + Math.random() * 110
      const x = Math.cos(angle) * reach
      const y = Math.sin(angle) * reach
      piece.animate(
        [
          { transform: "translate(-50%, -50%) rotate(0deg)", opacity: 1 },
          { transform: `translate(${x}px, ${y}px) rotate(${200 + Math.random() * 300}deg)`, opacity: 1, offset: 0.6 },
          { transform: `translate(${x}px, ${y + 70}px) rotate(600deg)`, opacity: 0 }
        ],
        { duration: 950, delay: 150, easing: "cubic-bezier(0.15, 0.7, 0.4, 1)" }
      )
      card.append(piece)
    }
  }
}
