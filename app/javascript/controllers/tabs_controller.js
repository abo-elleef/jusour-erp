import { Controller } from "@hotwired/stimulus"

// Generic client-side tab switcher: one button per tab (data-tabs-name-param),
// one panel per tab (data-tab-panel), matched by name. No page reload.
//
// Remembers the last selected tab in localStorage (per storageKey value), so it
// survives a full page reload triggered by something else on the same page —
// e.g. applying a date range or a filter — instead of always resetting to the
// first tab. Without a stored one it opens on the initial value, if given.
export default class extends Controller {
  static targets = ["tab", "panel"]
  static values = { storageKey: String, initial: String }

  connect() {
    const remembered = this.readStoredTab() || this.initialValue
    const initial = this.tabTargets.find((tab) => tab.dataset.tabsNameParam === remembered) || this.tabTargets[0]
    if (initial) this.select(initial.dataset.tabsNameParam)
  }

  switch(event) {
    this.select(event.params.name)
  }

  // For tabs inside one form (action "invalid->tabs#revealInvalid:capture"): the
  // browser can't focus a refused field in a hidden panel and would block the
  // save without a word, so open the panel of the first refused field.
  revealInvalid(event) {
    if (event.target !== this.element.querySelector("input:invalid, select:invalid, textarea:invalid")) return

    const panel = this.panelTargets.find((candidate) => candidate.contains(event.target))
    if (panel?.hidden) this.select(panel.dataset.tabPanel)
  }

  select(name) {
    this.tabTargets.forEach((tab) => {
      const active = tab.dataset.tabsNameParam === name
      tab.classList.toggle("border-amber-600", active)
      tab.classList.toggle("text-amber-700", active)
      tab.classList.toggle("border-transparent", !active)
      tab.classList.toggle("text-gray-500", !active)
      if (active) this.keepInRow(tab)
    })

    this.panelTargets.forEach((panel) => {
      panel.hidden = panel.dataset.tabPanel !== name
    })

    this.writeStoredTab(name)
    this.resizeCharts()
  }

  // On a phone the row of tabs may scroll sideways: bring the open tab into it.
  // Moves only the row, never the page; works the same in RTL.
  keepInRow(tab) {
    const row = tab.parentElement
    if (row.scrollWidth <= row.clientWidth) return

    const rowBox = row.getBoundingClientRect()
    const tabBox = tab.getBoundingClientRect()
    if (tabBox.left < rowBox.left) row.scrollLeft -= rowBox.left - tabBox.left
    else if (tabBox.right > rowBox.right) row.scrollLeft += tabBox.right - rowBox.right
  }

  // A chart drawn while its panel was hidden has no width and stays blank when
  // the panel is shown; Chart.js does not notice on its own. Resize after the
  // panel is laid out.
  resizeCharts() {
    requestAnimationFrame(() => {
      window.Chartkick?.eachChart((chart) => {
        if (!this.element.contains(chart.element)) return
        chart.getChartObject()?.resize?.()
      })
    })
  }

  readStoredTab() {
    if (!this.hasStorageKeyValue) return null

    try {
      return localStorage.getItem(this.storageName)
    } catch {
      return null
    }
  }

  writeStoredTab(name) {
    if (!this.hasStorageKeyValue) return

    try {
      localStorage.setItem(this.storageName, name)
    } catch {
      // private browsing, storage disabled, etc. — fine to just not remember
    }
  }

  get storageName() {
    return `tabs:${this.storageKeyValue}`
  }
}
