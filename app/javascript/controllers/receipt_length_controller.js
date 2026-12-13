import { Controller } from "@hotwired/stimulus"

// Sizes the printed page of an 80mm receipt to its content, so the roll stops
// where the text stops instead of feeding a full sheet. CSS has no "auto"
// page height (`size: 80mm auto` is ignored and the printer's default paper
// wins), so this measures the body and writes an exact @page size. Re-measured
// just before printing, after the logo has loaded.
//
// Two rules learned on a real 80mm printer:
// - The page is never shorter than it is wide. A short receipt (one invoice
//   line) measured under 80mm, Chrome took the page for landscape and printed
//   the text sideways along the roll.
// - The page margin is 0 (the body carries its own padding): with no margin
//   there is no room for Chrome's date/URL/page-number headers and footers.
const MM_PER_PX = 25.4 / 96
const PAGE_WIDTH_MM = 80
const MIN_HEIGHT_MM = 100

export default class extends Controller {
  connect() {
    this.style = document.createElement("style")
    document.head.appendChild(this.style)
    this.fit = this.fit.bind(this)
    window.addEventListener("beforeprint", this.fit)
    window.addEventListener("load", this.fit)
    this.fit()
  }

  disconnect() {
    window.removeEventListener("beforeprint", this.fit)
    window.removeEventListener("load", this.fit)
    this.style.remove()
  }

  fit() {
    const contentMm = Math.ceil(this.element.scrollHeight * MM_PER_PX) + 2
    const heightMm = Math.max(contentMm, MIN_HEIGHT_MM)
    this.style.textContent = `@page { size: ${PAGE_WIDTH_MM}mm ${heightMm}mm; margin: 0; }`
    this.element.dataset.pageHeightMm = heightMm
  }
}
