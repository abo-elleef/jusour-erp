import { Controller } from "@hotwired/stimulus"

// Searchable checkbox list for report filters (shared/_multi_select_filter).
// The checkboxes are the form fields, so this only opens/closes the panel,
// filters it by the search text and keeps the box's summary in step.
export default class extends Controller {
  static targets = ["button", "panel", "search", "option", "summary", "empty", "template"]
  static values = { allLabel: String, countLabel: String, searchUrl: String }

  connect() {
    this.boundOutside = this.closeOnOutside.bind(this)
    document.addEventListener("click", this.boundOutside)
  }

  disconnect() {
    document.removeEventListener("click", this.boundOutside)
    clearTimeout(this.searchTimer)
  }

  toggle() {
    this.panelTarget.classList.contains("hidden") ? this.open() : this.close()
  }

  open() {
    this.panelTarget.classList.remove("hidden")
    this.buttonTarget.setAttribute("aria-expanded", "true")
    this.searchTarget.focus()
  }

  close() {
    if (this.panelTarget.classList.contains("hidden")) return

    this.panelTarget.classList.add("hidden")
    this.buttonTarget.setAttribute("aria-expanded", "false")
    this.searchTarget.value = ""
    this.filter()
  }

  closeOnOutside(event) {
    if (!this.element.contains(event.target)) this.close()
  }

  keydown(event) {
    if (event.key === "Escape") {
      event.preventDefault()
      this.close()
      this.buttonTarget.focus()
    } else if (event.key === "Enter" && event.target === this.searchTarget) {
      // Enter in the search box ticks the only match instead of submitting.
      event.preventDefault()
      const visible = this.optionTargets.filter((li) => !li.hidden)
      if (visible.length === 1) {
        const box = visible[0].querySelector("input[type=checkbox]")
        box.checked = !box.checked
        this.refresh()
      }
    }
  }

  filter() {
    this.applyFilter()
    this.searchRemote()
  }

  // For a list too long to ship whole: the server's matches join the options.
  searchRemote() {
    clearTimeout(this.searchTimer)
    const q = this.searchTarget.value.trim()
    if (!this.searchUrlValue || q.length < 2) return

    this.searchTimer = setTimeout(async () => {
      try {
        const url = new URL(this.searchUrlValue, window.location.origin)
        url.searchParams.set("q", q)
        const response = await fetch(url, { headers: { Accept: "application/json" } })
        if (!response.ok) return
        this.addOptions(await response.json())
        this.applyFilter()
      } catch {
        // Offline or a server error: the shipped options still filter.
      }
    }, 250)
  }

  addOptions(found) {
    const known = new Set(this.checkboxes.map((box) => box.value))
    found.filter(({ value }) => !known.has(String(value))).forEach(({ value, label, keywords }) => {
      const li = this.templateTarget.content.firstElementChild.cloneNode(true)
      const box = li.querySelector("input")
      li.dataset.label = [label, keywords].filter(Boolean).join(" ").toLowerCase()
      li.querySelector("span").textContent = label
      box.value = value
      box.dataset.label = label
      this.emptyTarget.before(li)
    })
  }

  applyFilter() {
    const query = this.searchTarget.value.trim().toLowerCase()
    let shown = 0
    this.optionTargets.forEach((li) => {
      const match = !query || li.dataset.label.includes(query)
      li.hidden = !match
      if (match) shown++
    })
    this.emptyTarget.classList.toggle("hidden", shown > 0)
  }

  clear() {
    this.checkboxes.forEach((box) => { box.checked = false })
    this.refresh()
  }

  refresh() {
    const picked = this.checkboxes.filter((box) => box.checked)
    if (picked.length === 0) {
      this.summaryTarget.textContent = this.allLabelValue
    } else if (picked.length === 1) {
      this.summaryTarget.textContent = picked[0].dataset.label
    } else {
      this.summaryTarget.textContent = this.countLabelValue.replace("%{count}", picked.length)
    }
  }

  get checkboxes() {
    return Array.from(this.element.querySelectorAll("input[type=checkbox]"))
  }
}
