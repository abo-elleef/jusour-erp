import { Controller } from "@hotwired/stimulus"
import { applySelectionCaps, groupShowsPrices, priceFor, priceWithOption } from "utils/modifier_pricing"
import { formatMoney, modifierLabels } from "utils/offline_totals"
import { clearSubmissionKey, submissionKeyFor } from "utils/submission_key"
import { upsellSuggestions } from "utils/upsell"

// Customer self-ordering on the public menu.
//
// The cart lives in localStorage (per branch) and only holds ids, counts and the
// names to show. Every price the customer sees in the checkout comes from the
// server's quote, and the order itself is priced again on the server when sent.
export default class extends Controller {
  static targets = [
    "itemDialog", "itemName", "itemPrice", "itemGroups", "itemNote", "itemError", "itemQuantity",
    "itemForm", "itemImage", "itemImageBlur", "itemDescription",
    "cartBar", "cartCount",
    "checkoutDialog", "checkoutForm", "lines", "deliveryFields", "feeRow",
    "subtotal", "fee", "feeBefore", "total", "expectedRow", "expected", "checkoutError", "sendButton", "limitWarning", "prepayNote",
    "proofFields", "payToLabel", "payTo", "proofInput", "proofPreview",
    "upsellData", "upsellDialog", "upsellList", "upsellContinue"
  ]

  static values = {
    quoteUrl: String,
    createUrl: String,
    storageKey: String,
    startedAt: String,
    pickRequired: String,
    requiredLabel: String,
    upTo: String,
    // Split groups (12 pieces: 4 hot + 8 cold). Empty on a page that has none.
    splitTotal: String,
    splitAll: String,
    splitHalf: String,
    splitDone: String,
    splitLeft: String,
    splitIncomplete: String
  }

  connect() {
    this.cart = this.load()
    this.renderBar()
  }

  // ---- item popup -------------------------------------------------------

  open(event) {
    this.item = JSON.parse(event.currentTarget.dataset.item)
    this.reached("item")
    this.quantity = 1
    this.itemNameTarget.textContent = this.item.name
    this.itemPriceTarget.textContent = this.item.price
    this.itemNoteTarget.value = ""
    this.itemQuantityTarget.textContent = "1"
    this.hideError(this.itemErrorTarget)
    this.itemGroupsTarget.replaceChildren(...this.item.groups.map((group) => this.groupFieldset(group)))
    this.refreshPrices()
    this.showDetails()
    this.itemDialogTarget.showModal()
  }

  // Public menu only: the item's photo and description (the call-center popup
  // has neither target, and its item JSON carries neither field).
  showDetails() {
    if (this.hasItemDescriptionTarget) {
      this.itemDescriptionTarget.textContent = this.item.description || ""
      this.itemDescriptionTarget.classList.toggle("hidden", !this.item.description)
    }
    if (this.hasItemFormTarget) this.itemFormTarget.scrollTop = 0
    if (!this.hasItemImageTarget) return

    const image = this.item.image
    this.itemImageTarget.removeAttribute("data-loaded")
    if (image) {
      this.itemDialogTarget.dataset.photo = "on"
      this.itemImageBlurTarget.src = image
      this.itemImageTarget.alt = this.item.name
      this.itemImageTarget.src = image
      if (this.itemImageTarget.complete && this.itemImageTarget.naturalWidth) this.imageLoaded()
    } else {
      delete this.itemDialogTarget.dataset.photo
      this.itemImageTarget.removeAttribute("src")
      this.itemImageBlurTarget.removeAttribute("src")
    }
  }

  imageLoaded() {
    // Next frame, so the fade-in runs even when the photo was already cached.
    requestAnimationFrame(() => this.itemImageTarget.setAttribute("data-loaded", ""))
  }

  // A photo that will not load falls back to the plain popup, not an empty panel.
  imageFailed() {
    if (this.itemImageTarget.getAttribute("src")) delete this.itemDialogTarget.dataset.photo
  }

  closeItem() {
    this.itemDialogTarget.close()
  }

  increment() {
    this.quantity = Math.min(this.quantity + 1, 99)
    this.itemQuantityTarget.textContent = String(this.quantity)
  }

  decrement() {
    this.quantity = Math.max(this.quantity - 1, 1)
    this.itemQuantityTarget.textContent = String(this.quantity)
  }

  groupFieldset(group) {
    if (group.split) return this.splitFieldset(group)
    const fieldset = document.createElement("fieldset")
    fieldset.dataset.groupId = group.id
    const legend = document.createElement("legend")
    legend.className = "mb-2 flex items-center gap-2 text-sm font-semibold text-stone-900"
    legend.textContent = group.name
    if (group.required) {
      const badge = document.createElement("span")
      badge.className = "rounded-full bg-amber-100 px-2 py-0.5 text-[11px] font-medium text-amber-900"
      badge.textContent = this.requiredLabelValue
      legend.append(badge)
    }
    if (group.multi && group.max) {
      const cap = document.createElement("span")
      cap.className = "text-xs font-normal text-stone-500"
      cap.textContent = this.upToValue.replace("%{count}", group.max)
      legend.append(cap)
    }
    fieldset.append(legend)

    const list = document.createElement("div")
    list.className = "space-y-1.5"
    group.modifiers.forEach((mod) => {
      const label = document.createElement("label")
      label.className = "flex cursor-pointer items-center justify-between gap-3 rounded-lg border border-stone-200 px-3 py-2.5 text-sm has-[:checked]:border-amber-600 has-[:checked]:bg-amber-50"
      const left = document.createElement("span")
      left.className = "flex items-center gap-2.5"
      const input = document.createElement("input")
      input.type = group.multi ? "checkbox" : "radio"
      input.name = `group-${group.id}`
      input.value = mod.id
      input.dataset.name = mod.name
      input.className = "text-amber-700 focus:ring-amber-600/30"
      const name = document.createElement("span")
      name.textContent = mod.name
      left.append(input, name)
      label.append(left)
      if (this.groupHasPrices(group)) {
        // Filled by refreshPrices: the whole item price with this choice.
        const price = document.createElement("span")
        price.className = "flex items-baseline gap-1.5 tabular-nums"
        price.dataset.modifierPrice = mod.id
        label.append(price)
      }
      list.append(label)
    })
    fieldset.append(list)
    fieldset.addEventListener("change", () => {
      this.applyCaps()
      this.refreshPrices()
    })
    return fieldset
  }

  // A split group: the customer spreads the item's pieces across the options
  // (12 pieces: 4 hot + 8 cold). The same split-choice controller as the POS
  // keeps the counts in range; with two options, setting one fills the other.
  splitFieldset(group) {
    const wrap = document.createElement("div")
    wrap.dataset.controller = "split-choice"
    const fieldset = document.createElement("fieldset")
    fieldset.dataset.groupId = group.id
    fieldset.dataset.splitChoiceTarget = "group"
    fieldset.dataset.splitTotal = group.split
    fieldset.className = "space-y-1.5 rounded-lg data-[split-invalid=true]:ring-2 data-[split-invalid=true]:ring-rose-300"
    const legend = document.createElement("legend")
    legend.className = "mb-2 flex items-center gap-2 text-sm font-semibold text-stone-900"
    legend.textContent = group.name
    const total = document.createElement("span")
    total.className = "text-xs font-normal text-stone-500"
    total.textContent = this.splitTotalValue.replace("%{count}", group.split)
    legend.append(total)
    fieldset.append(legend)

    const stepClass = "h-10 w-10 shrink-0 rounded-lg border border-stone-200 text-lg font-semibold text-stone-700 hover:bg-stone-50"
    group.modifiers.forEach((mod) => {
      const id = `split-${group.id}-${mod.id}`
      const row = document.createElement("div")
      row.className = "flex items-center gap-2 rounded-lg border border-stone-200 px-3 py-2"
      const name = document.createElement("label")
      name.htmlFor = id
      name.className = "flex-1 text-sm text-stone-900"
      name.textContent = mod.name
      const less = this.stepButton("−", id, -1, stepClass)
      const input = document.createElement("input")
      input.type = "text"
      input.id = id
      input.inputMode = "numeric"
      input.autocomplete = "off"
      input.placeholder = "0"
      input.dataset.splitCount = ""
      input.dataset.splitGroup = group.id
      input.dataset.modifier = mod.id
      input.dataset.name = mod.name
      input.dataset.controller = "arabic-numerals"
      input.dataset.action = "input->arabic-numerals#normalize input->split-choice#type"
      input.className = "w-14 shrink-0 rounded-lg border border-stone-200 py-2 text-center text-base font-semibold tabular-nums focus:border-amber-600 focus:outline-none focus:ring-2 focus:ring-amber-600/30"
      const more = this.stepButton("+", id, 1, stepClass)
      row.append(name, less, input, more)
      fieldset.append(row)
    })

    const quick = document.createElement("div")
    quick.className = "flex flex-wrap items-center gap-2 pt-1"
    const chip = "rounded-full border border-amber-200 px-3 py-1 text-xs font-medium text-amber-900 hover:bg-amber-50"
    group.modifiers.forEach((mod) => {
      const button = document.createElement("button")
      button.type = "button"
      button.className = chip
      button.dataset.action = "split-choice#all"
      button.dataset.splitFor = `split-${group.id}-${mod.id}`
      button.textContent = this.splitAllValue.replace("%{option}", mod.name)
      quick.append(button)
    })
    if (group.modifiers.length === 2) {
      const half = document.createElement("button")
      half.type = "button"
      half.className = chip
      half.dataset.action = "split-choice#half"
      half.textContent = this.splitHalfValue
      quick.append(half)
    }
    const status = document.createElement("span")
    status.className = "ms-auto text-xs font-medium text-stone-600 tabular-nums"
    status.setAttribute("role", "status")
    status.dataset.splitStatus = ""
    status.dataset.doneText = this.splitDoneValue
    status.dataset.leftText = this.splitLeftValue
    quick.append(status)
    fieldset.append(quick)
    wrap.append(fieldset)
    // The "choose all pieces" message goes as soon as the customer fixes it.
    const clear = () => this.hideError(this.itemErrorTarget)
    wrap.addEventListener("input", clear)
    wrap.addEventListener("click", clear)
    return wrap
  }

  stepButton(text, inputId, delta, className) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = className
    button.textContent = text
    button.dataset.action = "split-choice#step"
    button.dataset.splitFor = inputId
    button.dataset.delta = String(delta)
    return button
  }

  // ---- prices in the popup (same rule as the POS customize modal) -------
  // Every priced choice shows the whole item price if picked ("110.00", not
  // "+35.00"), and the header follows what is picked. Combos carry no pricing.

  pricingGroup(group) {
    return this.item.pricing.groups.find((row) => row.id === group.id)
  }

  groupHasPrices(group) {
    const pricing = this.item.pricing
    return Boolean(pricing) && groupShowsPrices(this.pricingGroup(group), pricing.promos)
  }

  pickedIds() {
    return [...this.itemGroupsTarget.querySelectorAll("input:checked")].map((input) => input.value)
  }

  refreshPrices() {
    const pricing = this.item.pricing
    if (!pricing) return
    const picked = this.pickedIds()
    for (const group of this.item.groups) {
      const pricingGroup = this.pricingGroup(group)
      for (const mod of group.modifiers) {
        const slot = this.itemGroupsTarget.querySelector(`[data-modifier-price="${mod.id}"]`)
        if (slot) slot.innerHTML = this.priceHtml(priceWithOption(pricing, picked, pricingGroup, mod.id), "text-sm")
      }
    }
    this.itemPriceTarget.innerHTML = this.priceHtml(priceFor(pricing, picked), this.itemPriceTarget.dataset.priceSize || "text-sm")
  }

  priceHtml({ list, discount, final }, size) {
    const now = `<span class="${size} font-semibold ${discount ? "text-rose-700" : "text-amber-700"}">${formatMoney(final)}</span>`
    if (!discount) return now
    return `<span class="text-xs font-normal text-stone-400 line-through">${formatMoney(list)}</span> ${now}`
  }

  // "Up to N" groups: grey out the rest once N are ticked.
  applyCaps() {
    applySelectionCaps(
      this.item.groups.map((group) => ({ id: group.id, multi_select: group.multi, max_selections: group.max })),
      (groupId) => this.itemGroupsTarget.querySelectorAll(`input[name="group-${groupId}"]`)
    )
  }

  addToCart(event) {
    event.preventDefault()
    const picked = []
    for (const group of this.item.groups) {
      if (group.split) {
        // Every piece placed, as the server checks (Orders::ResolveLine).
        const inputs = [...this.itemGroupsTarget.querySelectorAll(`[data-split-group="${group.id}"]`)]
        const counts = inputs.map((input) => [input, Number.parseInt(input.value, 10) || 0])
        if (counts.reduce((sum, [, n]) => sum + n, 0) !== group.split) {
          this.showError(this.itemErrorTarget, this.splitIncompleteValue.replace("%{group}", group.name).replace("%{count}", group.split))
          inputs[0]?.closest("fieldset")?.setAttribute("data-split-invalid", "true")
          inputs[0]?.focus()
          this.checkoutNote({ refusal: "missing_choice" })
          return
        }
        counts.filter(([, n]) => n > 0).forEach(([input, n]) => picked.push({ id: input.dataset.modifier, name: input.dataset.name, quantity: n }))
        continue
      }
      const chosen = [...this.itemGroupsTarget.querySelectorAll(`input[name="group-${group.id}"]:checked`)]
      if (group.required && chosen.length === 0) {
        this.showError(this.itemErrorTarget, this.pickRequiredValue.replace("%{group}", group.name))
        this.checkoutNote({ refusal: "missing_choice" })
        return
      }
      chosen.forEach((input) => picked.push({ id: input.value, name: input.dataset.name }))
    }

    const note = this.itemNoteTarget.value.trim()
    // A split's counts are part of the line: 4 + 8 is not 6 + 6.
    const modifierIds = picked.map((m) => (m.quantity ? `${m.id}x${m.quantity}` : m.id)).sort()
    const key = `${this.item.kind}:${this.item.id}:${modifierIds.join(",")}`
    const same = !note && this.cart.find((line) => line.key === key && !line.notes)
    if (same) {
      same.quantity = Math.min(same.quantity + this.quantity, 99)
    } else {
      this.cart.push({
        key,
        kind: this.item.kind,
        id: this.item.id,
        name: this.item.name,
        modifiers: picked,
        quantity: this.quantity,
        notes: note
      })
    }
    this.save()
    this.renderBar()
    this.itemDialogTarget.close()
    this.reached("basket")
  }

  // For menu_visit_controller.js, which counts how far visitors get. The
  // call-center screen has no listener, so nothing is counted there.
  reached(step) {
    this.dispatch("step", { detail: { step } })
  }

  // Why a checkout may stop, for the same report: { fulfillment, field, refusal }.
  checkoutNote(detail) {
    this.dispatch("checkout", { detail })
  }

  // Focus covers a field left empty; change covers iPhone radios, which take no
  // focus. The area picker's visible box has no name; its hidden input does.
  fieldTouched(event) {
    const field = event.target.name ||
      event.target.closest("[data-controller~='searchable-select']")?.querySelector("input[type=hidden]")?.name
    if (field) this.checkoutNote({ field, fulfillment: this.fulfillment() })
  }

  // ---- cart -------------------------------------------------------------

  load() {
    try {
      const raw = window.localStorage.getItem(this.storageKeyValue)
      const cart = raw ? JSON.parse(raw) : []
      return Array.isArray(cart) ? cart : []
    } catch (_e) {
      return []
    }
  }

  save() {
    try {
      window.localStorage.setItem(this.storageKeyValue, JSON.stringify(this.cart))
    } catch (_e) {
      // Private mode or full storage: the cart still works for this page view.
    }
  }

  renderBar() {
    const count = this.cart.reduce((sum, line) => sum + line.quantity, 0)
    this.cartBarTarget.classList.toggle("hidden", count === 0)
    this.cartCountTarget.textContent = String(count)
    this.dispatch("cart", { detail: { count } }) // for menu_install_controller.js
  }

  removeLine(event) {
    this.cart.splice(Number(event.currentTarget.dataset.index), 1)
    this.save()
    this.renderBar()
    this.renderLines()
    if (this.cart.length === 0) {
      this.clearUpsell() // a new cart may be offered again
      this.checkoutDialogTarget.close()
    } else this.refreshQuote()
  }

  renderLines(quoteLines = null, errors = {}) {
    if (this.cart.length === 0) {
      const empty = document.createElement("li")
      empty.className = "py-3 text-sm text-stone-500"
      empty.textContent = this.linesTarget.dataset.emptyText
      this.linesTarget.replaceChildren(empty)
      return
    }

    let priced = 0
    const rows = this.cart.map((line, index) => {
      const li = document.createElement("li")
      li.className = "flex items-start justify-between gap-3 py-3"
      const info = document.createElement("div")
      info.className = "min-w-0"
      const title = document.createElement("p")
      title.className = "text-sm font-medium text-stone-900"
      title.textContent = `${line.quantity} × ${line.name}`
      info.append(title)
      const extra = [modifierLabels(line.modifiers).join("، "), line.notes].filter(Boolean).join(" — ")
      if (extra) {
        const detail = document.createElement("p")
        detail.className = "text-xs text-stone-500"
        detail.textContent = extra
        info.append(detail)
      }
      const offer = quoteLines && !errors[index] && quoteLines[priced]?.offer
      if (offer) {
        const tag = document.createElement("p")
        tag.className = "text-xs font-medium text-rose-700"
        tag.textContent = offer
        info.append(tag)
      }
      if (errors[index]) {
        const err = document.createElement("p")
        err.className = "text-xs font-medium text-rose-700"
        err.textContent = errors[index]
        info.append(err)
      }

      const side = document.createElement("div")
      side.className = "flex shrink-0 flex-col items-end gap-1"
      if (quoteLines && !errors[index] && quoteLines[priced]) {
        const price = document.createElement("span")
        price.className = "text-sm tabular-nums text-stone-900"
        price.textContent = quoteLines[priced].total
        side.append(price)
      }
      if (!errors[index]) priced += 1
      const remove = document.createElement("button")
      remove.type = "button"
      remove.className = "text-xs text-rose-700 hover:underline"
      remove.textContent = this.linesTarget.dataset.removeText
      remove.dataset.index = String(index)
      remove.dataset.action = "online-order#removeLine"
      side.append(remove)

      li.append(info, side)
      return li
    })
    this.linesTarget.replaceChildren(...rows)
  }

  // ---- checkout ---------------------------------------------------------

  openCheckout() {
    if (this.offerUpsell()) return
    this.showCheckout()
  }

  showCheckout() {
    this.hideError(this.checkoutErrorTarget)
    this.renderLines()
    this.checkoutDialogTarget.showModal()
    this.reached("checkout")
    this.checkoutNote({ fulfillment: this.fulfillment() })
    this.paymentChanged()
    this.refreshQuote()
  }

  closeCheckout() {
    this.checkoutDialogTarget.close()
  }

  fulfillmentChanged() {
    const delivery = this.fulfillment() === "delivery"
    this.deliveryFieldsTarget.classList.toggle("hidden", !delivery)
    this.feeRowTarget.classList.toggle("hidden", !delivery)
    this.feeRowTarget.classList.toggle("flex", delivery)
    this.showAreaFee()
    this.showExpected()
    this.refreshQuote()
  }

  // The fee shows the moment an area is picked (its price is on the option), and
  // the total waits for the server's quote instead of showing a stale sum.
  areaChanged() {
    this.showAreaFee()
    this.showExpected()
    this.refreshQuote()
  }

  showAreaFee() {
    if (this.fulfillment() !== "delivery") return
    const option = this.pickedArea()
    this.feeTarget.textContent = option ? option.fee : this.feeTarget.dataset.chooseText
    this.showFeeBefore(option?.fee_before)
    this.totalTarget.textContent = "…"
  }

  // The area's standard fee, struck through beside the offer's.
  showFeeBefore(text) {
    if (!this.hasFeeBeforeTarget) return
    this.feeBeforeTarget.textContent = text || ""
    this.feeBeforeTarget.classList.toggle("hidden", !text)
  }

  pickedArea() {
    const area = this.checkoutFormTarget.elements.delivery_area_id
    return area?.value ? this.areaOptions().find((o) => String(o.value) === String(area.value)) : null
  }

  // How long the order should take: the branch's preparation time for a pickup,
  // plus the road for the picked area. Hidden when the branch hasn't set it.
  showExpected() {
    const text = this.fulfillment() === "delivery" ? this.pickedArea()?.expected : this.expectedRowTarget.dataset.pickupText
    this.expectedTarget.textContent = text || ""
    this.expectedRowTarget.classList.toggle("hidden", !text)
    this.expectedRowTarget.classList.toggle("flex", Boolean(text))
  }

  // The areas offered in the searchable picker, each with its fee for display.
  areaOptions() {
    const holder = this.checkoutFormTarget.querySelector("[data-searchable-select-options]")
    try {
      return JSON.parse(holder?.dataset.searchableSelectOptions || "[]")
    } catch (_e) {
      return []
    }
  }

  fulfillment() {
    return this.checkoutFormTarget.querySelector("input[name=fulfillment]:checked")?.value || "pickup"
  }

  cartPayload() {
    return this.cart.map((line) => {
      const item = line.kind === "combo" ? { combo_id: line.id } : { menu_item_id: line.id }
      const split = Object.fromEntries(line.modifiers.filter((m) => m.quantity).map((m) => [m.id, m.quantity]))
      return { ...item, modifier_ids: line.modifiers.map((m) => m.id), split_quantities: split, quantity: line.quantity, notes: line.notes }
    })
  }

  async refreshQuote() {
    if (this.cart.length === 0) {
      this.applyPrepayOnly(false)
      return this.showLimit(null)
    }
    const form = this.checkoutFormTarget
    const body = {
      items: this.cartPayload(),
      fulfillment: this.fulfillment(),
      delivery_area_id: form.elements.delivery_area_id?.value
    }
    const seq = (this.quoteSeq = (this.quoteSeq || 0) + 1)
    try {
      const response = await this.post(this.quoteUrlValue, body)
      if (!response.ok || seq !== this.quoteSeq) return
      const quote = await response.json()
      this.renderLines(quote.lines, quote.errors)
      this.subtotalTarget.textContent = quote.subtotal
      this.totalTarget.textContent = quote.total
      this.renderPayTo()
      this.showLimit(quote.over_limit)
      this.applyPrepayOnly(Boolean(quote.prepay_only), quote.prepay_note)
      const areaPicked = this.checkoutFormTarget.elements.delivery_area_id?.value
      this.feeTarget.textContent = body.fulfillment === "delivery" && !areaPicked
        ? this.feeTarget.dataset.chooseText
        : quote.delivery_fee
      this.showFeeBefore(quote.delivery_fee_before)
    } catch (_e) {
      // Offline for a moment: keep what is shown; sending will report the problem.
    }
  }

  // ---- payment ----------------------------------------------------------

  // The radio the customer picked (a branch offering cash only has a hidden field).
  selectedPayment() {
    return this.checkoutFormTarget.querySelector("input[name=payment_method]:checked") ||
      this.checkoutFormTarget.querySelector("input[name=payment_method][type=hidden]")
  }

  prepaid() {
    return this.selectedPayment()?.dataset.prepaid === "true"
  }

  // Over the branch's pay-first amount (food plus delivery fee) only the "pay
  // before ordering" methods are offered: the others are hidden and, if one was
  // picked, the first pay-first method is picked instead. Under it, all come back.
  // The server refuses a pay-on-receipt method over the amount anyway.
  applyPrepayOnly(prepayOnly, note) {
    const radios = [...this.checkoutFormTarget.querySelectorAll("input[name=payment_method][type=radio]")]
    if (radios.length === 0) return
    radios.forEach((radio) => {
      const blocked = prepayOnly && radio.dataset.prepaid !== "true"
      radio.disabled = blocked
      radio.closest("label")?.classList.toggle("hidden", blocked)
    })
    const selected = radios.find((radio) => radio.checked)
    if (!selected || selected.disabled) {
      const first = radios.find((radio) => !radio.disabled)
      if (first) first.checked = true
    }
    if (this.hasPrepayNoteTarget) {
      if (prepayOnly && note) this.showError(this.prepayNoteTarget, note)
      else this.hideError(this.prepayNoteTarget)
    }
    this.paymentChanged()
  }

  // A "pay before ordering" method shows where to transfer and asks for the screenshot.
  paymentChanged() {
    if (!this.hasProofFieldsTarget) return
    this.proofFieldsTarget.classList.toggle("hidden", !this.prepaid())
    this.renderPayTo()
  }

  renderPayTo() {
    if (!this.hasPayToTarget) return
    const total = this.totalTarget.textContent
    this.payToLabelTarget.textContent = this.payToLabelTarget.dataset.template.replace("%{total}", total)
    this.renderPayToLines(this.selectedPayment()?.dataset.payTo || "")
  }

  // Each line of the branch's "pay to" text gets a Copy button. Built with
  // textContent: the text is typed by the branch, never treated as HTML.
  renderPayToLines(text) {
    const list = this.payToTarget
    list.replaceChildren()
    const lines = text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean)
    if (lines.length === 0) {
      const item = document.createElement("li")
      item.className = "text-sm text-stone-700"
      item.textContent = list.dataset.missingText
      list.append(item)
      return
    }

    lines.forEach((line) => {
      const item = document.createElement("li")
      item.className = "flex items-center justify-between gap-3 rounded-lg border border-amber-200 bg-white px-3 py-2"
      const value = document.createElement("span")
      value.className = "min-w-0 break-all text-base font-bold text-stone-900 select-all"
      value.dir = "auto"
      value.textContent = line
      const button = document.createElement("button")
      button.type = "button"
      button.className = "shrink-0 rounded-full border border-amber-600 px-3 py-1 text-xs font-semibold text-amber-800 hover:bg-amber-50"
      button.dataset.copyValue = copyValueFor(line)
      button.textContent = list.dataset.copyText
      item.append(value, button)
      list.append(item)
    })
  }

  async copyPayTo(event) {
    const button = event.target.closest("button[data-copy-value]")
    if (!button) return

    const copied = await copyToClipboard(button.dataset.copyValue)
    if (!copied) return
    button.textContent = this.payToTarget.dataset.copiedText
    clearTimeout(button.copyTimer)
    button.copyTimer = setTimeout(() => { button.textContent = this.payToTarget.dataset.copyText }, 2000)
  }

  // Checked here only to tell the customer early; the server checks again.
  proofChanged() {
    const input = this.proofInputTarget
    const file = input.files[0]
    this.hideError(this.checkoutErrorTarget)
    if (file && !this.acceptableProof(file)) {
      input.value = ""
      this.showError(this.checkoutErrorTarget, input.dataset.badText)
      this.checkoutNote({ refusal: "bad_proof" })
    }
    this.showProofPreview(input.files[0])
  }

  acceptableProof(file) {
    return ["image/jpeg", "image/png", "image/webp"].includes(file.type) && file.size > 0 && file.size <= 10 * 1024 * 1024
  }

  showProofPreview(file) {
    if (!this.hasProofPreviewTarget) return
    if (this.previewUrl) URL.revokeObjectURL(this.previewUrl)
    this.previewUrl = file ? URL.createObjectURL(file) : null
    this.proofPreviewTarget.src = this.previewUrl || ""
    this.proofPreviewTarget.classList.toggle("hidden", !file)
  }

  async send(event) {
    event.preventDefault()
    const form = this.checkoutFormTarget
    const button = this.sendButtonTarget
    const label = button.textContent
    const proof = this.prepaid() ? this.proofInputTarget.files[0] : null
    if (this.prepaid() && !proof) {
      this.showError(this.checkoutErrorTarget, this.proofInputTarget.dataset.missingText)
      this.checkoutNote({ refusal: "missing_proof" })
      return
    }
    button.disabled = true
    button.textContent = button.dataset.sendingText
    this.hideError(this.checkoutErrorTarget)

    const body = {
      items: this.cartPayload(),
      fulfillment: this.fulfillment(),
      customer_name: form.elements.customer_name.value,
      phone: form.elements.phone.value,
      delivery_area_id: form.elements.delivery_area_id?.value,
      address: form.elements.address?.value,
      note: form.elements.note.value,
      payment_method: this.selectedPayment()?.value || "cash"
    }
    body.submission_key = submissionKeyFor(this.submissionStorageKey(),
      [body, proof && [proof.name, proof.size, proof.lastModified]])
    body.upsell = this.upsellState()
    body.website = form.elements.website.value
    body.started_at = this.startedAtValue

    try {
      // Multipart, so a prepaid order can carry its screenshot; the order is one JSON field.
      const formData = new FormData()
      formData.append("order", JSON.stringify(body))
      if (proof) formData.append("payment_proof_image", proof)
      const response = await this.postForm(this.createUrlValue, formData)
      const data = await response.json()
      if (response.ok) {
        this.cart = []
        this.save()
        this.clearUpsell()
        clearSubmissionKey(this.submissionStorageKey())
        window.Turbo.visit(data.url)
        return
      }
      this.showError(this.checkoutErrorTarget, data.message)
      if (data.error === "bad_items") this.refreshQuote()
    } catch (_e) {
      this.showError(this.checkoutErrorTarget, document.documentElement.lang === "ar"
        ? "تعذر الاتصال. حاول مرة أخرى."
        : "Couldn't connect. Please try again.")
      this.checkoutNote({ refusal: "no_connection" })
    }
    button.disabled = Boolean(this.overLimit)
    button.textContent = label
  }

  submissionStorageKey() { return `${this.storageKeyValue}:submission` }

  // ---- upsell ----------------------------------------------------------
  // The same rules and matching as the POS popup (utils/upsell.js). Offered once
  // per cart: what was shown and added is kept next to the cart in localStorage
  // and sent with the order; the server records it when a cashier accepts.

  upsellData() {
    if (!this.hasUpsellDataTarget) return { rules: [], combos: {} }
    this._upsellData ||= JSON.parse(this.upsellDataTarget.textContent || "{}")
    return this._upsellData
  }

  upsellStorageKey() { return `${this.storageKeyValue}:upsell` }

  upsellState() {
    try {
      return JSON.parse(window.localStorage.getItem(this.upsellStorageKey()) || "null") || {}
    } catch (_e) {
      return {}
    }
  }

  saveUpsell(state) {
    try { window.localStorage.setItem(this.upsellStorageKey(), JSON.stringify(state)) } catch (_e) { /* see save() */ }
  }

  clearUpsell() {
    try { window.localStorage.removeItem(this.upsellStorageKey()) } catch (_e) { /* see save() */ }
  }

  offerUpsell() {
    if (!this.hasUpsellDialogTarget || this.upsellState().shown) return false
    const { rules, combos, max_shown: max } = this.upsellData()
    const lines = this.cart.flatMap((line) => {
      const ids = line.kind === "combo" ? (combos[line.id] || []) : [line.id]
      return ids.map((id) => ({ menu_item_id: id }))
    })
    this.suggestions = upsellSuggestions(rules || [], lines, max || undefined)
    if (this.suggestions.length === 0) return false

    this.ticked = new Set()
    this.saveUpsell({ shown: this.suggestions.map((rule) => rule.id), accepted: [] })
    this.renderUpsell()
    this.upsellDialogTarget.showModal()
    this.upsellContinueTarget.focus()
    return true
  }

  renderUpsell() {
    const rows = this.suggestions.map((rule, index) => {
      const on = this.ticked.has(rule.id)
      const li = document.createElement("li")
      const button = document.createElement("button")
      button.type = "button"
      button.dataset.action = "online-order#upsellToggle"
      button.dataset.index = String(index)
      button.dataset.testid = "online-upsell-row"
      button.setAttribute("aria-pressed", String(on))
      button.className = `flex w-full items-center gap-3 rounded-xl border px-4 py-3 text-start transition-colors ${
        on ? "border-emerald-400 bg-emerald-50" : "border-stone-200 bg-white hover:border-stone-300"}`
      const key = document.createElement("span")
      key.className = "grid h-6 w-6 shrink-0 place-items-center rounded-md bg-stone-100 text-xs font-semibold text-stone-600"
      key.textContent = String(index + 1)
      const label = document.createElement("span")
      label.className = "flex-1 text-sm font-medium text-stone-900"
      label.textContent = rule.label
      const price = document.createElement("span")
      price.className = "text-sm tabular-nums text-stone-600"
      price.dir = "ltr"
      price.textContent = `+${formatMoney(rule.price_cents)}`
      const tick = document.createElement("span")
      tick.className = "w-4 text-emerald-600"
      tick.textContent = on ? "✓" : ""
      if (this.upsellDialogTarget.dataset.keys === "true") button.append(key)
      button.append(label, price, tick)
      li.append(button)
      return li
    })
    this.upsellListTarget.replaceChildren(...rows)
    const { continueText, addText } = this.upsellDialogTarget.dataset
    this.upsellContinueTarget.textContent = this.ticked.size > 0 ? addText : continueText
  }

  upsellToggle(event) {
    this.flipUpsell(Number(event.currentTarget.dataset.index))
  }

  flipUpsell(index) {
    const rule = this.suggestions?.[index]
    if (!rule) return
    if (this.ticked.has(rule.id)) this.ticked.delete(rule.id)
    else this.ticked.add(rule.id)
    this.renderUpsell()
    this.upsellContinueTarget.focus()
  }

  // 1-4 (Latin or Arabic digits) tick; Enter goes on. The call-center agent
  // keeps both hands on the keyboard, like the POS.
  upsellKey(event) {
    const digit = event.key.length === 1 ? ("١٢٣٤".indexOf(event.key) + 1 || Number.parseInt(event.key, 10)) : 0
    if (digit >= 1 && digit <= 4) {
      event.preventDefault()
      this.flipUpsell(digit - 1)
    } else if (event.key === "Enter") {
      event.preventDefault()
      this.upsellContinue()
    }
  }

  upsellCancel(event) {
    event.preventDefault()
    this.upsellContinue()
  }

  // Ticked items go in the cart (one each, merged with the same line), then the
  // checkout sheet opens with the new total either way.
  upsellContinue() {
    if (!this.upsellDialogTarget.open) return
    const accepted = []
    for (const rule of this.suggestions.filter((r) => this.ticked.has(r.id))) {
      const modifiers = rule.modifier_id ? [{ id: rule.modifier_id, name: rule.modifier_name }] : []
      const key = `menu_item:${rule.menu_item_id}:${modifiers.map((m) => m.id).join(",")}`
      const same = this.cart.find((line) => line.key === key && !line.notes)
      if (same) same.quantity = Math.min(same.quantity + 1, 99)
      else this.cart.push({ key, kind: "menu_item", id: rule.menu_item_id, name: rule.item_name, modifiers, quantity: 1, notes: "" })
      accepted.push(rule.id)
    }
    this.saveUpsell({ ...this.upsellState(), accepted })
    this.save()
    this.renderBar()
    this.upsellDialogTarget.close()
    this.showCheckout()
  }

  post(url, body) {
    return fetch(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json",
        "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content
      },
      body: JSON.stringify(body)
    })
  }

  postForm(url, formData) {
    return fetch(url, {
      method: "POST",
      headers: {
        Accept: "application/json",
        "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content
      },
      body: formData
    })
  }

  // Over the branch's pay-first amount with no pay-first method on offer: say so
  // up front and hold the Send button. The server refuses it anyway; this only
  // saves the customer typing their details.
  showLimit(message) {
    // The quote is asked again on every change; the refusal is one.
    if (message && !this.overLimit) this.checkoutNote({ refusal: "too_large" })
    this.overLimit = Boolean(message)
    if (message) this.showError(this.limitWarningTarget, message)
    else this.hideError(this.limitWarningTarget)
    this.sendButtonTarget.disabled = this.overLimit
  }

  showError(target, message) {
    target.textContent = message
    target.classList.remove("hidden")
  }

  hideError(target) {
    target.textContent = ""
    target.classList.add("hidden")
  }
}

// A phone or account number is copied as bare digits (Arabic-Indic digits turned
// into 0-9, spaces and dashes dropped) so it pastes cleanly into the wallet app.
// Anything else (an InstaPay address, a name) is copied as typed.
function copyValueFor(line) {
  const western = line.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x06F0))
  return /^[+\d\s-]+$/.test(western) ? western.replace(/[\s-]/g, "") : line
}

async function copyToClipboard(text) {
  try {
    await navigator.clipboard.writeText(text)
    return true
  } catch {
    // Older phone browsers, or a page not served over https.
    const area = document.createElement("textarea")
    area.value = text
    area.setAttribute("readonly", "")
    area.style.position = "fixed"
    area.style.opacity = "0"
    document.body.append(area)
    area.select()
    const ok = document.execCommand("copy")
    area.remove()
    return ok
  }
}
