import { Controller } from "@hotwired/stimulus"

// Finds accounts by code or name as you type. It only marks matching rows
// (data-match) and the table (data-searching); the .account-table styles do the
// hiding, so the open sections and the zero-accounts switch are left as they were.
export default class extends Controller {
  static targets = ["input", "row", "empty"]

  connect() {
    // Back returns to the same search: kept on the history entry, beside the
    // open sections (see row_groups_controller), so a fresh visit starts empty.
    this.inputTarget.value = window.history.state?.accountSearch || ""
    this.filter()
    this.remember = this.remember.bind(this)
    document.addEventListener("turbo:before-visit", this.remember)
  }

  disconnect() {
    document.removeEventListener("turbo:before-visit", this.remember)
  }

  remember() {
    window.history.replaceState({ ...window.history.state, accountSearch: this.inputTarget.value }, "")
  }

  filter() {
    const query = this.normalize(this.inputTarget.value)
    let matches = 0
    this.rowTargets.forEach((row) => {
      const match = query !== "" && this.normalize(row.dataset.account).includes(query)
      row.toggleAttribute("data-match", match)
      if (match) matches += 1
    })
    this.element.toggleAttribute("data-searching", query !== "")
    this.emptyTarget.hidden = query === "" || matches > 0
  }

  // Arabic digits and the letters people type interchangeably count as the same.
  normalize(text) {
    return text.toLowerCase()
      .replace(/[٠-٩]/g, (digit) => digit.charCodeAt(0) - 0x0660)
      .replace(/[أإآٱ]/g, "ا").replace(/ة/g, "ه").replace(/ى/g, "ي")
      .replace(/\s+/g, " ").trim()
  }
}
