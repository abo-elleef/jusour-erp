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

// Signed amounts on Arabic pages carry invisible direction marks (ltr_number in
// ApplicationHelper). A spreadsheet would read them as text, so a copy leaves
// them out. The rows go along as a table too, or a spreadsheet would lose the
// columns.
document.addEventListener("copy", (event) => {
  const selection = document.getSelection()
  const text = selection?.toString() ?? ""
  if (!/[\u2066\u2069]/.test(text)) return

  const unmarked = (string) => string.replace(/[\u2066\u2069]/g, "")
  let copy = document.createElement("div")
  copy.append(selection.getRangeAt(0).cloneContents())
  copy.querySelectorAll("button, svg").forEach((element) => element.remove())
  // Part of a table comes without the elements around it.
  for (const [child, parent] of [["td, th", "tr"], ["tr, tbody, thead, tfoot", "table"]]) {
    if (![...copy.children].some((element) => element.matches(child))) continue
    const wrapper = document.createElement(parent)
    wrapper.append(...copy.childNodes)
    copy = document.createElement("div")
    copy.append(wrapper)
  }

  event.clipboardData.setData("text/plain", unmarked(text))
  event.clipboardData.setData("text/html", unmarked(copy.innerHTML))
  event.preventDefault()
})

// A form submission that ends on one of our error pages (ErrorsController sets
// the header) must show that page. Turbo would silently reload the current page
// on a 404 or 422, and print "Content missing" inside a frame.
document.addEventListener("turbo:before-fetch-response", async (event) => {
  const { response } = event.detail.fetchResponse
  if (!response.headers.has("X-Error-Page")) return

  event.preventDefault()
  const html = await response.clone().text()
  document.open()
  document.write(html)
  document.close()
})

if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/service-worker.js").catch(() => {})
  })
}

// Android Chrome offers to install Jusour with this event, often before any
// Stimulus controller is connected; keep it for push_notifications_controller.js,
// which shows its own Install banner, or for menu_install_controller.js on a
// restaurant's online menu. Only on phones on those pages: the POS and desktops
// keep the browser's own install offer. The offer is for the manifest the page
// has right now, which Turbo may swap (moving to another branch's menu).
window.addEventListener("beforeinstallprompt", (event) => {
  if (!document.querySelector("#push-banner, link[data-install-offer]") || !window.matchMedia("(pointer: coarse)").matches) return
  event.preventDefault()
  window.jusourInstallPrompt = event
  window.jusourInstallManifest = document.querySelector("link[rel='manifest']")?.href
  window.dispatchEvent(new Event("jusour:installable"))
})
window.addEventListener("appinstalled", () => { window.jusourInstallPrompt = null })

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
