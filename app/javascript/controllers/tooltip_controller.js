import { Controller } from "@hotwired/stimulus"

// An info icon that reveals its panel on hover where the device supports hover,
// and on tap where it doesn't (touch devices fire no real hover, and a tap that
// only opened it would need a second, unrelated tap elsewhere to close it again).
// Keyboard focus always reveals it, independent of pointer capability.
export default class extends Controller {
  static targets = ["panel"]

  connect() {
    this.hoverCapable = window.matchMedia?.("(hover: hover)").matches ?? true
    this.onOutsideClick = this.onOutsideClick.bind(this)
    this.onEscape = this.onEscape.bind(this)
  }

  disconnect() {
    this.removeDismissListeners()
  }

  onMouseEnter() {
    if (this.hoverCapable) this.open()
  }

  onMouseLeave() {
    if (this.hoverCapable) this.close()
  }

  onFocus() {
    this.open()
  }

  onBlur() {
    this.close()
  }

  // Hover already opens/closes it on a hover-capable device, so a mouse click
  // there would just re-close what the mouseenter above it opened. A keyboard
  // "click" (Enter/Space on a button, event.detail 0) still toggles.
  toggle(event) {
    if (this.hoverCapable && event.detail !== 0) return

    event.stopPropagation()
    this.panelTarget.classList.contains("hidden") ? this.open() : this.close()
  }

  open() {
    this.panelTarget.classList.remove("hidden")
    this.clampToVisibleArea()
    document.addEventListener("click", this.onOutsideClick)
    document.addEventListener("keydown", this.onEscape)
  }

  close() {
    this.panelTarget.classList.add("hidden")
    this.panelTarget.style.transform = ""
    this.removeDismissListeners()
  }

  // The panel always anchors to the trigger's start edge, which is correct
  // until the trigger sits near the edge of the screen, or of a card or table
  // that cuts off what overflows it (e.g. the last column), and the panel would
  // be cut short. A physical pixel shift via transform corrects for that
  // regardless of LTR/RTL, which only affects which logical edge "start" was in
  // the first place.
  clampToVisibleArea() {
    const panel = this.panelTarget
    panel.style.transform = ""
    const rect = panel.getBoundingClientRect()
    const { left, right } = this.visibleBounds(rect.width)
    let shiftX = 0
    if (rect.right > right) shiftX = right - rect.right
    if (rect.left + shiftX < left) shiftX = left - rect.left
    if (shiftX !== 0) panel.style.transform = `translateX(${shiftX}px)`
  }

  // The window, narrowed by every ancestor that clips sideways. One too narrow
  // to hold the panel is ignored: it would be cut off there either way.
  visibleBounds(width) {
    const margin = 12
    let left = margin
    let right = window.innerWidth - margin
    for (let el = this.element.parentElement; el && el !== document.body; el = el.parentElement) {
      if (getComputedStyle(el).overflowX === "visible") continue

      const box = el.getBoundingClientRect()
      const newLeft = Math.max(left, box.left + margin)
      const newRight = Math.min(right, box.right - margin)
      if (newRight - newLeft >= width) [left, right] = [newLeft, newRight]
    }
    return { left, right }
  }

  removeDismissListeners() {
    document.removeEventListener("click", this.onOutsideClick)
    document.removeEventListener("keydown", this.onEscape)
  }

  onOutsideClick(event) {
    if (!this.element.contains(event.target)) this.close()
  }

  onEscape(event) {
    if (event.key === "Escape") this.close()
  }
}
