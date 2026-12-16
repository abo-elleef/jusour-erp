import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "hidden"]
  // browseOnOpen (on by default): when the box still shows the picked option,
  // opening it lists every option, marks and scrolls to the picked one, and
  // selects the text, so another can be scrolled to or typed over straight away
  // instead of first clearing the box.
  // searchUrl (optional): for lists too long to ship whole. Typing (2+
  // characters) also asks GET searchUrl?q=… for [{ value, label, keywords }],
  // which join the options attribute, so picking and labels work as for the
  // shipped ones.
  static values = {
    placeholder: String,
    clearOnEmpty: { type: Boolean, default: false },
    browseOnOpen: { type: Boolean, default: true },
    searchUrl: String
  }

  connect() {
    // The <ul> menu ships inside the element but is moved to <body> so it isn't
    // clipped by overflow:hidden ancestors. That move mutates the DOM, which can
    // make a parent controller's MutationObserver (stock-transfer-lines,
    // nested-line-sortable) trigger a disconnect/connect cycle on this element —
    // and disconnect() destroys the menu.
    //
    // So connect() has to cope with the menu being absent and build a fresh one.
    // Previously it bailed out in that case, leaving a control with no menu and no
    // listeners: permanently unsearchable. It bit whichever row connected while the
    // parent was still initialising, i.e. the first line, which is why adding a row
    // and deleting the first one "fixed" it.
    if (this._connected && this.menu && this.menu.isConnected) {
      // Genuine double-connect on a healthy instance — nothing to rebuild.
      this.syncInputFromSelected()
      return
    }

    this.highlightIndex = -1
    this.teardownListeners()
    this.menu = this.adoptMenu() || this.buildMenu()

    this.boundCloseOnOutside = this.closeOnOutsideClick.bind(this)
    this.boundRepositionMenu = this.repositionMenu.bind(this)
    this.boundHandleMenuMouseDown = this.handleMenuMouseDown.bind(this)
    this.boundOpenOnClick = this.openOnClick.bind(this)
    this.boundKeepSelection = this.keepSelectionOnMouseUp.bind(this)

    this.menu.addEventListener("mousedown", this.boundHandleMenuMouseDown)
    // Bound here rather than in each view's data-action, so every picker gets it,
    // inline markup included. The input is kept so teardown removes the same one.
    this.clickInput = this.inputTarget
    this.clickInput.addEventListener("click", this.boundOpenOnClick)
    this.clickInput.addEventListener("mouseup", this.boundKeepSelection)
    document.addEventListener("click", this.boundCloseOnOutside)
    window.addEventListener("resize", this.boundRepositionMenu)
    window.addEventListener("scroll", this.boundRepositionMenu, true)

    this._connected = true
    this.syncInputFromSelected()
  }

  // Take the server-rendered <ul> out to <body>, if it is still there.
  adoptMenu() {
    const inElement = this.element.querySelector("[data-searchable-select-target='menu']")
    if (!inElement) return null

    this.menuHost.appendChild(inElement)
    return inElement
  }

  // A modal <dialog> sits in the browser's top layer, above everything on
  // <body>, so a picker inside one (POS Order details) keeps its menu inside the
  // dialog. Everywhere else the menu goes to <body> as before.
  get menuHost() {
    return this.element.closest("dialog") || document.body
  }

  // Recreate it when a previous disconnect already destroyed it. Mirrors the markup
  // in shared/_searchable_select.html.erb.
  buildMenu() {
    const menu = document.createElement("ul")
    menu.setAttribute("data-searchable-select-target", "menu")
    menu.setAttribute("role", "listbox")
    menu.className = "hidden overflow-auto rounded-xl border border-gray-200 bg-white shadow-lg py-1"
    this.menuHost.appendChild(menu)
    return menu
  }

  teardownListeners() {
    if (this.boundHandleMenuMouseDown && this.menu) {
      this.menu.removeEventListener("mousedown", this.boundHandleMenuMouseDown)
    }
    if (this.boundOpenOnClick && this.clickInput) {
      this.clickInput.removeEventListener("click", this.boundOpenOnClick)
      this.clickInput.removeEventListener("mouseup", this.boundKeepSelection)
    }
    if (this.boundCloseOnOutside) document.removeEventListener("click", this.boundCloseOnOutside)
    if (this.boundRepositionMenu) {
      window.removeEventListener("resize", this.boundRepositionMenu)
      window.removeEventListener("scroll", this.boundRepositionMenu, true)
    }
  }

  disconnect() {
    clearTimeout(this._searchTimer)
    this.teardownListeners()
    if (this.menu) this.menu.remove()
    this.menu = null
    this._connected = false
  }

  get options() {
    const parent = this.element.closest("[data-searchable-select-options]")
    if (!parent) return []

    try {
      return JSON.parse(parent.dataset.searchableSelectOptions || "[]")
    } catch {
      return []
    }
  }

  syncInputFromSelected() {
    const selected = this.hiddenTarget.value
    const match = this.options.find((option) => String(option.value) === String(selected))
    this.inputTarget.value = match ? match.label : ""
  }

  filter() {
    if (this.clearOnEmptyValue && this.inputTarget.value.trim() === "" && this.hiddenTarget.value !== "") {
      this.hiddenTarget.value = ""
      this.hiddenTarget.dispatchEvent(new Event("change", { bubbles: true }))
    }
    this.open()
    this.renderOptions(this.inputTarget.value)
    this.searchRemote(this.inputTarget.value)
  }

  searchRemote(query) {
    if (!this.searchUrlValue) return
    clearTimeout(this._searchTimer)
    const q = query.trim()
    if (q.length < 2) return

    this._searchTimer = setTimeout(async () => {
      try {
        const url = new URL(this.searchUrlValue, window.location.origin)
        url.searchParams.set("q", q)
        const response = await fetch(url, { headers: { Accept: "application/json" } })
        if (!response.ok) return
        this.mergeOptions(await response.json())
        // Only if the box still asks the same thing and the list is open.
        if (this.menu && !this.menu.classList.contains("hidden") && this.inputTarget.value.trim() === q) {
          this.renderOptions(this.inputTarget.value)
        }
      } catch {
        // Offline or a server error: the shipped options still filter.
      }
    }, 250)
  }

  mergeOptions(extra) {
    const parent = this.element.closest("[data-searchable-select-options]")
    if (!parent || !Array.isArray(extra) || extra.length === 0) return
    const options = this.options
    const known = new Set(options.map((option) => String(option.value)))
    const added = extra.filter((option) => !known.has(String(option.value)))
    if (added.length) parent.dataset.searchableSelectOptions = JSON.stringify([...options, ...added])
  }

  open() {
    this.menu.classList.remove("hidden")
    this.inputTarget.setAttribute("aria-expanded", "true")
    if (this.browseOnOpenValue && this.showingSelectedLabel) {
      this.renderOptions("")
      this.inputTarget.select()
      this.selectedOnOpen = true
      this.scrollToSelected()
    } else {
      this.renderOptions(this.inputTarget.value)
    }
    this.repositionMenu()
  }

  // A pick closes the list but leaves focus in the box, so the focus action
  // would not fire again: a second click on the box reopens it instead. The
  // first click into the box is handled by focus, which has already opened it.
  openOnClick() {
    if (this.menu && this.menu.classList.contains("hidden")) this.open()
  }

  // Opened by a click, the box gets focus on mousedown (which selects its text
  // above) and Chrome/Safari then drop that selection on mouseup. Keep it.
  keepSelectionOnMouseUp(event) {
    if (!this.selectedOnOpen) return
    this.selectedOnOpen = false
    event.preventDefault()
  }

  // Bring the picked option into view and start the arrow keys from it.
  scrollToSelected() {
    const items = Array.from(this.menu.querySelectorAll("[data-value]"))
    const index = items.findIndex((item) => item.dataset.value === String(this.hiddenTarget.value))
    if (index < 0) return
    this.highlightIndex = index
    const item = items[index]
    this.menu.scrollTop = Math.max(0, item.offsetTop - (this.menu.clientHeight - item.offsetHeight) / 2)
  }

  get showingSelectedLabel() {
    const selected = this.hiddenTarget.value
    const match = this.options.find((option) => String(option.value) === String(selected))
    return Boolean(match) && this.inputTarget.value === match.label
  }

  close() {
    this.menu.classList.add("hidden")
    this.inputTarget.setAttribute("aria-expanded", "false")
    this.highlightIndex = -1
    this.selectedOnOpen = false
    this.syncInputFromSelected()
  }

  closeOnOutsideClick(event) {
    if (this.element.contains(event.target) || this.menu.contains(event.target)) return

    this.close()
  }

  repositionMenu() {
    if (this.menu.classList.contains("hidden")) return

    const rect = this.inputTarget.getBoundingClientRect()
    const maxHeight = 224
    const gap = 4
    const spaceBelow = window.innerHeight - rect.bottom - gap
    const spaceAbove = rect.top - gap
    const openAbove = spaceBelow < 160 && spaceAbove > spaceBelow
    const availableHeight = Math.max(120, openAbove ? spaceAbove : spaceBelow)

    this.menu.style.position = "fixed"
    this.menu.style.left = `${rect.left}px`
    this.menu.style.width = `${rect.width}px`
    this.menu.style.maxHeight = `${Math.min(maxHeight, availableHeight)}px`
    this.menu.style.zIndex = "60"

    if (openAbove) {
      this.menu.style.top = "auto"
      this.menu.style.bottom = `${window.innerHeight - rect.top + gap}px`
    } else {
      this.menu.style.top = `${rect.bottom + gap}px`
      this.menu.style.bottom = "auto"
    }
  }

  renderOptions(query = "") {
    const typed = query.trim().toLowerCase()
    const normalized = this.normalizeDigits(typed)
    const matches = this.options
      .filter((option) => {
        const haystack = `${option.code || ""} ${option.label} ${option.keywords || ""}`.toLowerCase()
        return haystack.includes(typed) || haystack.includes(normalized)
      })
    // A product whose code (`code`) is exactly what was typed comes first, so
    // "23" then Enter picks product 23 and not 123 or a name holding "23".
    const exactCode = (option) => normalized !== "" && option.code != null &&
      String(option.code).toLowerCase() === normalized
    const filtered = [...matches.filter(exactCode), ...matches.filter((option) => !exactCode(option))]

    if (filtered.length === 0) {
      this.menu.innerHTML = `<li class="px-3 py-2 text-sm text-gray-500">${this.noResultsText}</li>`
      this.repositionMenu()
      return
    }

    const selected = this.hiddenTarget.value
    // Options may carry a `group` (already sorted by the server): a header row
    // opens each run of the same group. Headers have no data-value, so the
    // keyboard and mouse picking skip them.
    let currentGroup
    this.menu.innerHTML = filtered.map((option, index) => {
      const active = String(option.value) === String(selected)
      const subLine = option.hint || (option.aliases && option.aliases.length ? option.aliases.join(" · ") : "")
      const aliasLine = subLine
        ? `<span class="block text-xs text-gray-400 truncate">${this.escapeHtml(subLine)}</span>`
        : ""
      // An option may carry a `badge` (a short pill after its name) and
      // `emphasis` (an accent edge), e.g. an entry that stands for a group.
      const badge = option.badge
        ? `<span class="shrink-0 rounded-full bg-amber-100 px-2 py-0.5 text-[11px] font-semibold text-amber-800">${this.escapeHtml(option.badge)}</span>`
        : ""
      const codeTag = option.code != null
        ? `<span dir="ltr" class="shrink-0 rounded bg-gray-100 px-1.5 py-0.5 text-[11px] font-mono text-gray-600">${this.escapeHtml(String(option.code))}</span>`
        : ""
      const emphasis = option.emphasis ? "border-s-4 border-amber-400 ps-2" : ""
      const nameClass = option.emphasis ? "truncate font-semibold" : "truncate"
      const check = active
        ? `<svg class="ms-auto h-4 w-4 shrink-0 text-amber-600" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true"><path fill-rule="evenodd" d="M16.7 5.3a1 1 0 0 1 0 1.4l-8 8a1 1 0 0 1-1.4 0l-4-4a1 1 0 1 1 1.4-1.4L8 12.6l7.3-7.3a1 1 0 0 1 1.4 0Z" clip-rule="evenodd"/></svg>`
        : ""
      let header = ""
      if (option.group && option.group !== currentGroup) {
        currentGroup = option.group
        header = `<li role="presentation" data-group-header
          class="sticky top-0 z-10 bg-gray-50 px-3 py-1.5 text-xs font-semibold text-gray-500 border-y border-gray-100 first:border-t-0">${this.escapeHtml(option.group)}</li>`
      }
      return `${header}<li role="option" data-value="${option.value}" data-index="${index}" aria-selected="${active}"
        class="cursor-pointer px-3 py-2 text-sm text-gray-900 hover:bg-amber-50 ${emphasis} ${active ? "bg-amber-50/80 font-medium" : ""}">
        <span class="flex items-center gap-2">${codeTag}<span class="${nameClass}">${this.escapeHtml(option.label)}</span>${badge}${check}</span>${aliasLine}</li>`
    }).join("")

    this.repositionMenu()
  }

  handleMenuMouseDown(event) {
    const item = event.target.closest("[data-value]")
    if (!item) return

    event.preventDefault()
    this.setValue(item.dataset.value)
    this.close()
    this.swallowFollowingClick()
  }

  // The pick happens on mousedown and the menu hides at once, so the mouseup
  // lands on whatever was under it. A click whose press and release hit
  // different elements is fired on their common ancestor — inside a <dialog>
  // that is often the dialog itself, which our "click the backdrop to close"
  // handlers read as a click outside, closing the popup the cashier is using.
  // Swallow that one click. The next mousedown drops the guard, so a click
  // that never came (mouse released outside the window) cannot eat a later one.
  swallowFollowingClick() {
    const swallow = (event) => {
      event.stopPropagation()
      event.preventDefault()
      window.removeEventListener("mousedown", release, true)
    }
    const release = () => window.removeEventListener("click", swallow, true)
    window.addEventListener("click", swallow, { capture: true, once: true })
    window.addEventListener("mousedown", release, { capture: true, once: true })
  }

  setValue(value) {
    const match = this.options.find((option) => String(option.value) === String(value))
    this.hiddenTarget.value = value
    this.inputTarget.value = match ? match.label : ""
    this.hiddenTarget.dispatchEvent(new Event("change", { bubbles: true }))
    this.element.dispatchEvent(new CustomEvent("searchable-select:change", { bubbles: true, detail: { value } }))
  }

  keydown(event) {
    if (!this.menu) return

    const items = this.menu.querySelectorAll("[data-value]")
    if (event.key === "ArrowDown") {
      event.preventDefault()
      if (this.menu.classList.contains("hidden")) this.open()
      this.highlightIndex = Math.min(this.highlightIndex + 1, items.length - 1)
      this.updateHighlight(items)
    } else if (event.key === "ArrowUp") {
      event.preventDefault()
      this.highlightIndex = Math.max(this.highlightIndex - 1, 0)
      this.updateHighlight(items)
    } else if (event.key === "Enter") {
      if (this.menu.classList.contains("hidden")) return

      event.preventDefault()
      const item = items[this.highlightIndex] || items[0]
      if (item) {
        this.setValue(item.dataset.value)
        this.close()
      }
    } else if (event.key === "Escape") {
      this.close()
    }
  }

  updateHighlight(items) {
    items.forEach((item, index) => {
      item.classList.toggle("bg-amber-50", index === this.highlightIndex)
      item.classList.toggle("font-medium", index === this.highlightIndex)
    })
  }

  // Arabic-Indic and Persian digits (and the Arabic decimal comma) typed in
  // the box match codes stored with Western digits: ٢٣ finds 23.
  normalizeDigits(text) {
    return text
      .replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660))
      .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x06F0))
      .replace(/\u066B/g, ".")
  }

  escapeHtml(text) {
    return text
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/"/g, "&quot;")
  }

  get noResultsText() {
    return this.element.dataset.searchableSelectNoResults || "No matches"
  }
}
