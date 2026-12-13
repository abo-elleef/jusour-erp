import { Controller } from "@hotwired/stimulus"

// For a screen-high scroll box (e.g. a wide table with pinned headings and
// totals) that sits lower down a scrolling page. Normally the wheel over the
// box scrolls the box, so the page never moves and the box's bottom part
// (totals, sideways scrollbar) stays below the screen.
//
// Scrolling down over the box first moves the page until the box is docked
// at the top of the page area; only then does the box itself scroll. Going
// up, the browser's own behaviour already fits: the box scrolls back to its
// top, then the page follows.
//
// With hold (data-dock-scroll-hold-value="true"), once the box is docked and
// scrolled to its end, further scrolling down no longer moves the page past it,
// so pinned headings stay on screen. Use it only when nothing below the box
// needs reaching.
export default class extends Controller {
  static values = { hold: Boolean }

  connect() {
    this.scroller = this.#scrollParent(this.element.parentElement)
    this.onWheel = this.#wheel.bind(this)
    this.element.addEventListener("wheel", this.onWheel, { passive: false })
  }

  disconnect() {
    this.element.removeEventListener("wheel", this.onWheel)
  }

  #wheel(event) {
    if (!this.scroller || event.ctrlKey) return // ctrlKey: pinch zoom

    const deltaY = this.#pixels(event.deltaY, event.deltaMode)
    if (deltaY <= 0 || Math.abs(event.deltaX) > Math.abs(event.deltaY)) return

    const gap = this.element.getBoundingClientRect().top - this.#scrollerTop()
    if (gap <= 0.5) { // docked: let the box scroll
      const boxRoom = this.element.scrollHeight - this.element.clientHeight - this.element.scrollTop
      if (this.holdValue && boxRoom <= 0.5) event.preventDefault() // box at its end: keep the page still
      return
    }

    const room = this.scroller.scrollHeight - this.scroller.clientHeight - this.scroller.scrollTop
    if (room <= 0.5) return // page can't move further: let the box scroll

    event.preventDefault()
    const pageStep = Math.min(deltaY, gap, room)
    this.scroller.scrollTop += pageStep
    // Whatever the page couldn't take goes to the box, so a big flick isn't lost.
    if (deltaY > pageStep) this.element.scrollTop += deltaY - pageStep
  }

  #scrollerTop() {
    return this.scroller === document.scrollingElement ? 0 : this.scroller.getBoundingClientRect().top
  }

  #pixels(delta, mode) {
    if (mode === 1) return delta * 16 // lines
    if (mode === 2) return delta * this.element.clientHeight // pages
    return delta
  }

  #scrollParent(node) {
    for (let el = node; el && el !== document.body; el = el.parentElement) {
      const overflowY = getComputedStyle(el).overflowY
      if ((overflowY === "auto" || overflowY === "scroll") && el.scrollHeight > el.clientHeight) return el
    }
    return document.scrollingElement
  }
}
