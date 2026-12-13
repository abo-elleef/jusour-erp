import { Controller } from "@hotwired/stimulus"

// Sizes the printed page of an 80mm receipt to its content, so the roll stops
// where the text stops instead of feeding a full sheet. CSS has no "auto"
// page height (`size: 80mm auto` is ignored and the printer's default paper
// wins), so this measures the body and writes an exact @page size. Re-measured
// just before printing, after the logo has loaded.
const MM_PER_PX = 25.4 / 96
const MARGIN_MM = 3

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
    const heightMm = Math.ceil(this.element.scrollHeight * MM_PER_PX) + MARGIN_MM * 2 + 2
    this.style.textContent = `@page { size: 80mm ${heightMm}mm; margin: ${MARGIN_MM}mm; }`
    this.element.dataset.pageHeightMm = heightMm
  }
}
