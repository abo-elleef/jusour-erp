import { Controller } from "@hotwired/stimulus"

// Keeps the active tab of a sideways-scrolling tab strip on screen. On a phone
// the strip is wider than the screen, so a tab near the end would sit hidden
// off the edge. Centres the active tab ([aria-current="page"]) by scrolling the
// strip only, never the page. Works in RTL too: scrollBy uses screen
// direction, not reading direction.
export default class extends Controller {
  connect() {
    requestAnimationFrame(() => this.reveal())
  }

  reveal() {
    const tab = this.element.querySelector('[aria-current="page"]')
    if (!tab || this.element.scrollWidth <= this.element.clientWidth) return

    const strip = this.element.getBoundingClientRect()
    const box = tab.getBoundingClientRect()
    const offset = (box.left + box.width / 2) - (strip.left + strip.width / 2)
    this.element.scrollBy({ left: offset, behavior: "instant" })
  }
}
