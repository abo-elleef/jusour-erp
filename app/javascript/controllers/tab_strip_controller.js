import { Controller } from "@hotwired/stimulus"

// A row of tabs that scrolls sideways on a narrow screen: keeps the active
// tab (aria-current="page") in view, so a phone opened on a later tab does
// not show a row of other tabs with the current one off the edge. Moves only
// the row, never the page.
export default class extends Controller {
  connect() {
    const active = this.element.querySelector("[aria-current='page']")
    if (!active || this.element.scrollWidth <= this.element.clientWidth) return

    const row = this.element.getBoundingClientRect()
    const tab = active.getBoundingClientRect()
    if (tab.left < row.left) {
      this.element.scrollLeft -= row.left - tab.left + 16
    } else if (tab.right > row.right) {
      this.element.scrollLeft += tab.right - row.right + 16
    }
  }
}
