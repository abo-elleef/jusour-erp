import { Controller } from "@hotwired/stimulus"

// Opens the print dialog as soon as a print view has rendered (the reports'
// "Print" button opens ?print=1 in a new tab, unpaginated). Waits for images
// (a receipt logo) so the printed page is measured and drawn with them.
export default class extends Controller {
  connect() {
    const ready = document.readyState === "complete"
      ? Promise.resolve()
      : new Promise((resolve) => window.addEventListener("load", resolve, { once: true }))
    ready.then(() => requestAnimationFrame(() => window.print()))
  }
}
