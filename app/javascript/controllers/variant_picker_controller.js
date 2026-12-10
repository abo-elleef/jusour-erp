import { Controller } from "@hotwired/stimulus"

// Variant popup for a line form. The product search lists one "all versions"
// entry per product family (value "family:<id>"); picking it opens a popup with
// a chip per variant and a quantity box under each. On Add, the first variant
// fills the line that was being edited and every other one gets a new line —
// added with the form's own "add line" button and filled the way a normal pick
// is, so the host controller sets units, price and totals as usual.
//
// Stock on each chip is for the branch picked on the form, if any.
//
// Bundle rows use the same popup to pick the versions of an "any version"
// item (pickBundle): the units must add up to what the row needs (units per
// bundle × bundles), and the picks go into the row's variant-picks JSON input
// instead of new lines. A credit note passes caps: at most what is left to
// return of each version.
export default class extends Controller {
  static targets = ["dialog", "title", "body", "addButton", "counter"]
  static values = { families: Object, rowSelector: String, addSelector: String, pickLabels: Object }

  // The lines controller may draw bundle rows before this one connects.
  connect() {
    setTimeout(() => this.element.querySelectorAll(".bundle-row").forEach((row) => this.labelPicks(row)), 0)
  }

  picked(event) {
    const value = String(event.detail?.value || "")
    if (!value.startsWith("family:")) return

    const row = event.target.closest(this.rowSelectorValue)
    const family = this.familiesValue[value.slice("family:".length)]
    this.clearRow(row)
    if (!row || !family) return

    this.row = row
    this.quota = null
    this.open(family)
  }

  // A bundle row's "any version" button.
  pickBundle(event) {
    event.preventDefault()
    const button = event.currentTarget
    const row = button.closest(".bundle-row")
    const family = this.familiesValue[button.dataset.familyId]
    if (!row || !family) return

    const caps = button.dataset.caps ? JSON.parse(button.dataset.caps) : null
    this.quota = {
      row, button, caps,
      familyId: button.dataset.familyId,
      required: Number(button.dataset.per || 0) * this.bundleCount(row),
      current: this.rowPicks(row)[button.dataset.familyId] || {}
    }
    const shown = caps ? { ...family, variants: family.variants.filter((v) => caps[v.id] > 0) } : family
    this.open(shown)
  }

  open(family) {
    this.family = family
    this.titleTarget.textContent = family.name
    if (this.hasCounterTarget) this.counterTarget.classList.toggle("hidden", !this.quota)
    const location = this.element.querySelector("select[name$='[location_id]']")?.value
    const multi = family.options.length > 1
    const groups = new Map()
    family.variants.forEach((variant) => {
      const key = multi ? variant.values[0] : ""
      if (!groups.has(key)) groups.set(key, [])
      groups.get(key).push(variant)
    })

    this.bodyTarget.replaceChildren(...[...groups.entries()].map(([heading, variants]) => {
      const section = document.createElement("div")
      section.className = "space-y-2"
      if (heading) {
        const h = document.createElement("div")
        h.className = "text-xs font-semibold text-gray-500"
        h.textContent = `${family.options[0]}: ${heading}`
        section.append(h)
      }
      const grid = document.createElement("div")
      grid.className = "grid grid-cols-[repeat(auto-fill,minmax(5.25rem,1fr))] gap-2"
      variants.forEach((variant) => grid.append(this.chip(variant, multi, location)))
      section.append(grid)
      return section
    }))
    this.dialogTarget.showModal()
    this.bodyTarget.querySelector("input")?.focus()
    this.updateCounter()
  }

  chip(variant, multi, location) {
    const label = (multi ? variant.values.slice(1) : variant.values).join(" · ") || variant.name
    const stock = location ? (variant.stock[location] || 0)
      : Object.values(variant.stock).reduce((sum, qty) => sum + qty, 0)

    const wrap = document.createElement("label")
    wrap.className = "min-w-0 rounded-xl border px-2 py-2 text-center cursor-text " +
      (stock > 0 ? "border-gray-200 bg-white text-gray-900" : "border-gray-200 bg-gray-50 text-gray-600")
    wrap.title = variant.name

    const name = document.createElement("bdi")
    name.className = "block text-sm font-semibold truncate"
    name.textContent = label
    const qty = document.createElement("span")
    qty.className = "block text-[11px] tabular-nums " + (stock > 0 ? "text-gray-500" : "text-red-400")
    qty.textContent = this.formatQty(stock)
    const input = document.createElement("input")
    input.type = "text"
    input.inputMode = "numeric"
    input.autocomplete = "off"
    input.placeholder = "0"
    input.dataset.variantId = variant.id
    input.dataset.variantName = variant.name
    if (this.quota) {
      const current = this.quota.current[variant.id]
      if (current) input.value = String(current)
      const cap = this.quota.caps?.[variant.id]
      if (cap !== undefined) {
        input.dataset.cap = cap
        qty.textContent = `≤ ${this.formatQty(cap)}`
        qty.dir = "ltr"
        qty.className = "block text-[11px] tabular-nums text-gray-500"
      }
    }
    input.className = "mt-1 w-full rounded-lg border border-gray-200 bg-white px-2 py-1 text-center text-sm font-medium text-gray-900 tabular-nums focus:border-amber-500 focus:ring-amber-500"
    input.addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); this.add() }
    })
    // Picked chips change colour inside their own border: an outer ring
    // would be clipped by the scrolling body.
    const mark = () => {
      const picked = this.toNumber(input.value) > 0
      wrap.classList.toggle("!border-amber-400", picked)
      wrap.classList.toggle("!bg-amber-50", picked)
    }
    input.addEventListener("input", () => { mark(); this.updateCounter() })
    wrap.append(name, qty, input)
    mark()
    return wrap
  }

  // Quota mode: "picked / required", green when it matches; Add only then.
  updateCounter() {
    if (!this.quota || !this.hasCounterTarget) {
      if (this.hasAddButtonTarget) this.addButtonTarget.disabled = false
      return
    }
    const inputs = [...this.bodyTarget.querySelectorAll("input[data-variant-id]")]
    const picked = inputs.reduce((sum, input) => sum + this.toNumber(input.value), 0)
    const overCap = inputs.some((input) => input.dataset.cap !== undefined && this.toNumber(input.value) > Number(input.dataset.cap))
    const ok = picked === this.quota.required && !overCap
    this.counterTarget.textContent = `${this.formatQty(picked)} / ${this.formatQty(this.quota.required)}`
    this.counterTarget.className = "rounded-full px-2.5 py-0.5 text-sm font-semibold tabular-nums " +
      (ok ? "bg-green-100 text-green-800" : "bg-red-100 text-red-700")
    if (this.hasAddButtonTarget) this.addButtonTarget.disabled = !ok
  }

  async add(event) {
    event?.preventDefault()
    const picks = [...this.bodyTarget.querySelectorAll("input[data-variant-id]")]
      .map((input) => ({ id: input.dataset.variantId, name: input.dataset.variantName, qty: this.toNumber(input.value) }))
      .filter((pick) => pick.qty > 0)
    if (this.quota) return this.savePicks(picks)
    this.dialogTarget.close()
    if (picks.length === 0) return

    let row = this.row
    for (const [index, pick] of picks.entries()) {
      if (index > 0) {
        row = this.newRow()
        // Stimulus wires a new line's controllers and actions on the next
        // tick; filling it before that would skip units and price.
        await new Promise((resolve) => setTimeout(resolve, 0))
      }
      if (row) this.fillRow(row, pick)
    }
  }

  savePicks(picks) {
    if (this.hasAddButtonTarget && this.addButtonTarget.disabled) return
    const { row, familyId } = this.quota
    const all = this.rowPicks(row)
    all[familyId] = Object.fromEntries(picks.map((pick) => [pick.id, pick.qty]))
    const input = row.querySelector("[data-role='variant-picks']")
    if (input) input.value = JSON.stringify(all)
    this.quota = null
    this.dialogTarget.close()
    this.labelPicks(row)
  }

  // Relabels a bundle row's "any version" buttons (the lines controller
  // fires bundle-updated after it draws them and when the bundle count changes).
  refreshRow(event) {
    const row = event.detail?.row
    if (row) this.labelPicks(row)
  }

  labelPicks(row) {
    const picks = this.rowPicks(row)
    const count = this.bundleCount(row)
    row.querySelectorAll("[data-role='variant-pick']").forEach((button) => {
      const family = this.familiesValue[button.dataset.familyId]
      const chosen = picks[button.dataset.familyId] || {}
      const required = Number(button.dataset.per || 0) * count
      const picked = Object.values(chosen).reduce((sum, qty) => sum + Number(qty || 0), 0)
      const names = Object.entries(chosen).map(([id, qty]) => {
        const variant = family?.variants.find((v) => v.id === id)
        return `${variant ? variant.values.join(" ") : "?"}×${this.formatQty(qty)}`
      })
      const ok = required > 0 && picked === required
      const prompt = (this.pickLabelsValue.choose || "%{name}").replace("%{name}", button.dataset.familyName || "")
      button.replaceChildren()
      const text = document.createElement("bdi")
      text.textContent = names.length ? `${button.dataset.familyName}: ${names.join(" · ")}` : prompt
      const badge = document.createElement("span")
      badge.className = "ms-2 tabular-nums"
      badge.textContent = `(${this.formatQty(picked)}/${this.formatQty(required)})`
      button.append(text, badge)
      button.classList.toggle("border-green-300", ok)
      button.classList.toggle("bg-green-50", ok)
      button.classList.toggle("text-green-800", ok)
      button.classList.toggle("border-red-300", !ok)
      button.classList.toggle("bg-red-50", !ok)
      button.classList.toggle("text-red-700", !ok)
    })
  }

  rowPicks(row) {
    try {
      const parsed = JSON.parse(row.querySelector("[data-role='variant-picks']")?.value || "{}")
      return parsed && typeof parsed === "object" ? parsed : {}
    } catch (_) {
      return {}
    }
  }

  bundleCount(row) {
    return Math.max(0, Math.floor(this.toNumber(row.querySelector("[data-role='bundle-qty']")?.value)))
  }

  cancel(event) {
    event?.preventDefault()
    this.quota = null
    this.dialogTarget.close()
  }

  // A click on the dark backdrop closes the popup.
  backdrop(event) {
    if (event.target !== this.dialogTarget) return
    this.quota = null
    this.dialogTarget.close()
  }

  newRow() {
    const button = this.element.querySelector(this.addSelectorValue)
    if (!button) return null
    button.click()
    const rows = this.element.querySelectorAll(this.rowSelectorValue)
    return rows[rows.length - 1]
  }

  fillRow(row, pick) {
    const select = row.querySelector("[data-controller~='searchable-select']")
    const hidden = select?.querySelector("input[type='hidden']")
    const box = select?.querySelector("input[type='text']")
    if (!hidden) return
    hidden.value = pick.id
    if (box) box.value = pick.name
    hidden.dispatchEvent(new Event("change", { bubbles: true }))
    select.dispatchEvent(new CustomEvent("searchable-select:change", { bubbles: true, detail: { value: pick.id } }))

    const qty = row.querySelector("input[name*='[quantity]']")
    if (qty) {
      qty.value = String(pick.qty)
      qty.dispatchEvent(new Event("input", { bubbles: true }))
    }
  }

  // The family entry is not a product: the line goes back to empty.
  clearRow(row) {
    const select = row?.querySelector("[data-controller~='searchable-select']")
    const hidden = select?.querySelector("input[type='hidden']")
    const box = select?.querySelector("input[type='text']")
    if (hidden) hidden.value = ""
    if (box) box.value = ""
  }

  toNumber(value) {
    const ascii = String(value || "")
      .replace(/[٠-٩]/g, (d) => d.charCodeAt(0) - 0x0660)
      .replace(/[۰-۹]/g, (d) => d.charCodeAt(0) - 0x06F0)
      .replace(/[٫]/g, ".")
    return parseFloat(ascii) || 0
  }

  formatQty(value) {
    return Number(value).toLocaleString(undefined, { maximumFractionDigits: 3 })
  }
}
