// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

// The mouse wheel must never change a number field's value. Browsers step a
// focused <input type="number"> on wheel, so users who scroll the page with
// the pointer over a field change it without noticing. Blurring the field
// first removes the trigger and still lets the page scroll.
document.addEventListener("wheel", (event) => {
  const el = document.activeElement
  if (el instanceof HTMLInputElement && el.type === "number" && el === event.target) {
    el.blur()
  }
}, { capture: true, passive: true })

if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/service-worker.js").catch(() => {})
  })
}

// Charts next to a Turbo Frame that advances the URL (data-turbo-action
// "advance", e.g. report tabs and view switches) went blank: the frame renders
// first, then the promoted visit fires turbo:before-render and Chartkick
// destroys every chart, including the ones just drawn. After each render,
// redraw a chart that lost its drawing by re-running the script Chartkick put
// right after its container.
document.addEventListener("turbo:render", () => {
  if (!window.Chartkick) return
  document.querySelectorAll("script").forEach((script) => {
    const container = script.previousElementSibling
    if (!container?.id || !script.textContent.includes("Chartkick")) return
    if (window.Chartkick.charts[container.id]) return

    const fresh = document.createElement("script")
    fresh.textContent = script.textContent
    script.replaceWith(fresh)
  })
})
