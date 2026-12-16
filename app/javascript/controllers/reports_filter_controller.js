import { Controller } from "@hotwired/stimulus"
import { normalizeSearch } from "controllers/pos_menu_search_controller"

// Search box on the Reports page: filters report names as you type. Typing a
// group's name shows the whole group. Enter opens the first match, Esc clears.
export default class extends Controller {
  static targets = ["input", "group", "item", "empty"]

  // Also re-applies the text the browser kept when coming back to the page.
  connect() {
    this.filter()
  }

  filter() {
    const words = normalizeSearch(this.inputTarget.value).split(" ").filter(Boolean)
    const matches = (text) => words.every((word) => text.includes(word))

    this.groupTargets.forEach((group) => {
      const groupName = normalizeSearch(group.dataset.search)
      const items = this.itemTargets.filter((item) => group.contains(item))
      items.forEach((item) => {
        item.classList.toggle("hidden", !matches(`${groupName} ${normalizeSearch(item.dataset.search)}`))
      })
      group.classList.toggle("hidden", items.every((item) => item.classList.contains("hidden")))
    })

    this.emptyTarget.classList.toggle("hidden", this.visibleItems().length > 0)
  }

  keydown(event) {
    if (event.isComposing) return
    if (event.key === "Enter" && this.inputTarget.value.trim()) {
      event.preventDefault()
      this.visibleItems()[0]?.querySelector("a").click()
    } else if (event.key === "Escape") {
      this.inputTarget.value = ""
      this.filter()
    }
  }

  visibleItems() {
    return this.itemTargets.filter((item) => !item.classList.contains("hidden"))
  }
}
