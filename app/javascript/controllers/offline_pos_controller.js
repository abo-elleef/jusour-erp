import { Controller } from "@hotwired/stimulus"
import { allOrders, deleteMeta, deviceCode, getMeta, getOrder, nextCounter, putOrder } from "utils/offline_db"
import { applyCheapestFree } from "utils/cheapest_free"
import { computeTotals, formatMoney, lineTotal, modifierLabels, parseAmountToCents } from "utils/offline_totals"
import { groupShowsPrices } from "utils/modifier_pricing"
import { buildProductionTicket, buildReceipt, toBase64, widthCharsFor } from "utils/escpos_canvas"
import { isReachable, syncQueuedOrders } from "utils/offline_sync"
import { upsellSuggestions } from "utils/upsell"

// The register that works with no internet.
//
// Everything on screen is drawn here from the snapshot the online POS stored in
// IndexedDB: the menu, the prices, the tax rates and where each printer is. Taking
// an order never touches the server. The order is written to IndexedDB, the receipt
// and kitchen tickets are built in the browser and sent to the print agent on this
// computer (which only needs the LAN), and the order waits in the queue until the
// internet is back and utils/offline_sync pushes it to Rails.

const HEARTBEAT_MS = 6000
// An order handed over from the online register is taken up only this soon after
// the switch; past that it is someone's forgotten cart, not the customer at the till.
const HANDOFF_MAX_AGE_MS = 6 * 60 * 60 * 1000
const AGENT_CHECK_MS = 15000
const PRINT_ATTEMPTS = 3

const esc = (value) =>
  String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c])

const uuid = () =>
  crypto.randomUUID
    ? crypto.randomUUID()
    : "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, (c) => {
        const r = (Math.random() * 16) | 0
        return (c === "x" ? r : (r & 0x3) | 0x8).toString(16)
      })

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

const BTN = "min-h-11 px-4 rounded-xl text-sm font-semibold transition-colors"
const BTN_ACCENT = `${BTN} bg-amber-600 hover:bg-amber-700 text-white`
const BTN_PLAIN = `${BTN} border border-gray-200 bg-white hover:bg-gray-50 text-gray-700`
const BTN_DARK = `${BTN} bg-stone-900 hover:bg-stone-800 text-white disabled:opacity-40 disabled:pointer-events-none`
const INPUT = "w-full rounded-xl border border-gray-200 bg-white px-3 py-2.5 text-sm focus:outline-none focus:ring-2 focus:ring-amber-500/30"

export default class extends Controller {
  static targets = ["root"]
  static values = { labels: Object, posUrl: String }

  async connect() {
    this.cart = this.emptyCart()
    this.category = "all"
    this.modal = null
    this.online = false
    this.upStreak = 0
    this.syncing = false
    this.syncNote = null
    this.agentOk = null
    this.orders = []
    this.printChain = Promise.resolve()

    this.onClick = (event) => this.handleClick(event)
    this.onInput = (event) => this.handleInput(event)
    this.onKeydown = (event) => this.upsellKeydown(event)
    this.element.addEventListener("click", this.onClick)
    this.element.addEventListener("input", this.onInput)
    document.addEventListener("keydown", this.onKeydown)

    this.snapshot = await getMeta("snapshot")
    this.orders = await allOrders()
    const carried = this.snapshot ? await this.takeHandoff() : null
    this.renderShell()
    if (!this.snapshot) return
    if (carried) this.announceHandoff(carried)

    this.heartbeatTimer = setInterval(() => this.heartbeat(), HEARTBEAT_MS)
    this.agentTimer = setInterval(() => this.checkAgent(), AGENT_CHECK_MS)
    this.heartbeat()
    this.checkAgent()
  }

  disconnect() {
    this.element.removeEventListener("click", this.onClick)
    this.element.removeEventListener("input", this.onInput)
    document.removeEventListener("keydown", this.onKeydown)
    clearInterval(this.heartbeatTimer)
    clearInterval(this.agentTimer)
  }

  // ── Labels ────────────────────────────────────────────────────────────────

  t(key, vars = {}) {
    return String(this.labelsValue[key] ?? key).replace(/%\{(\w+)\}/g, (_, name) => vars[name] ?? "")
  }

  // ── Rendering ─────────────────────────────────────────────────────────────

  region(name) {
    return this.rootTarget.querySelector(`[data-region='${name}']`)
  }

  draw(name) {
    const el = this.region(name)
    if (el) el.innerHTML = this[`${name}Html`]()
  }

  renderShell() {
    if (!this.snapshot) {
      this.rootTarget.innerHTML = `
        <div class="m-auto max-w-md text-center p-6">
          <p class="text-sm text-gray-700 mb-4">${esc(this.t("no_snapshot"))}</p>
          <a href="${esc(this.posUrlValue)}" data-turbo="false" class="${BTN_ACCENT} inline-flex items-center">${esc(this.t("back_to_pos"))}</a>
        </div>`
      return
    }

    this.rootTarget.innerHTML = `
      <div data-region="header" class="shrink-0"></div>
      <div data-region="banner" class="shrink-0"></div>
      <div class="flex flex-col lg:flex-row flex-1 min-h-0 overflow-hidden">
        <section class="flex flex-col min-h-0 flex-1 lg:flex-none lg:w-3/4 bg-gray-50 min-w-0" data-region="menu"></section>
        <aside class="flex flex-col min-h-0 shrink-0 h-[52vh] lg:h-full lg:flex-none lg:w-1/4 bg-stone-50 border-t lg:border-t-0 lg:border-s border-stone-200/80 shadow-[0_0_24px_rgba(0,0,0,0.06)]" data-region="cart"></aside>
      </div>
      <div data-region="modal"></div>
      <div data-region="toasts" class="fixed bottom-4 left-1/2 -translate-x-1/2 z-[100] flex flex-col items-center gap-2 w-[min(100vw-2rem,24rem)] pointer-events-none"></div>`
    ;["header", "banner", "menu", "cart", "modal"].forEach((name) => this.draw(name))
  }

  headerHtml() {
    const { location, workstation, user } = this.snapshot
    const where = [location?.name, workstation?.name, user?.name].filter(Boolean).join(" · ")
    const queued = this.orders.length
    const agentDot =
      this.agentOk === null ? "bg-gray-300" : this.agentOk ? "bg-emerald-500" : "bg-red-500"
    const agentTitle = this.agentOk === false ? this.t("agent_down") : ""

    return `
      <header class="flex items-center justify-between gap-3 px-4 py-2.5 border-b border-gray-200 bg-white">
        <div class="flex items-center gap-3 min-w-0">
          <span class="text-lg font-bold tracking-tight text-gray-900 whitespace-nowrap">${esc(this.t("title"))}</span>
          <span class="text-xs text-gray-500 truncate">${esc(where)}</span>
        </div>
        <div class="flex items-center gap-2 shrink-0">
          <span class="inline-block w-2.5 h-2.5 rounded-full ${agentDot}" title="${esc(agentTitle)}"></span>
          <button type="button" data-act="open-orders" class="${BTN_PLAIN}">
            ${esc(this.t("orders_title"))}
            ${queued ? `<span class="ms-1 text-xs font-bold bg-amber-500 text-white rounded-full px-2 py-0.5 tabular-nums">${queued}</span>` : ""}
          </button>
          ${this.online ? `<a href="${esc(this.posUrlValue)}" data-turbo="false" class="${BTN_ACCENT} inline-flex items-center">${esc(this.t("back_to_pos"))}</a>` : ""}
        </div>
      </header>`
  }

  bannerHtml() {
    const rows = []

    if (this.online) {
      rows.push(this.bannerRow("bg-green-600 text-white", this.t("back_online"), { note: this.syncNote, sync: true }))
    } else {
      rows.push(this.bannerRow("bg-yellow-500 text-yellow-900", this.t("banner")))
    }

    if (!this.snapshot.location) rows.push(this.bannerRow("bg-red-100 text-red-900", this.t("select_branch")))
    if (!this.snapshot.drawer_session_id) rows.push(this.bannerRow("bg-amber-50 text-amber-800", this.t("no_drawer")))

    const saved = this.snapshot.saved_at ? new Date(this.snapshot.saved_at).toLocaleString() : null
    if (saved) rows.push(`<p class="px-4 py-1 text-[11px] text-gray-500 bg-white border-b border-gray-100">${esc(this.t("stale_menu", { time: saved }))}</p>`)

    return rows.join("")
  }

  bannerRow(classes, message, { note = null, sync = false } = {}) {
    return `
      <div class="px-4 py-2 text-sm font-medium flex flex-wrap items-center gap-x-4 gap-y-1 ${classes}" role="alert">
        <span class="flex-1 min-w-0">${esc(message)}</span>
        ${note ? `<span class="text-xs opacity-90">${esc(note)}</span>` : ""}
        ${sync && this.orders.length ? `<button type="button" data-act="sync-now" class="text-xs font-semibold underline">${esc(this.t("sync_now"))}</button>` : ""}
      </div>`
  }

  menuHtml() {
    const { menu, location } = this.snapshot
    if (!location) return ""
    if (menu.items.length === 0 && menu.combos.length === 0) {
      return `<p class="text-center text-gray-500 py-16 text-sm">${esc(this.t("menu_empty"))}</p>`
    }

    const pill = (value, label) => {
      const active = this.category === value
      const classes = active
        ? "bg-gray-900 text-white border-gray-900"
        : "bg-white text-gray-700 border-gray-200 hover:bg-stone-100"
      return `<button type="button" data-act="category" data-value="${esc(value)}" class="shrink-0 min-h-10 px-4 rounded-xl border text-sm font-semibold transition-colors md:w-full md:text-start md:py-3 md:leading-snug ${classes}">${esc(label)}</button>`
    }

    const pills = [pill("all", this.t("all"))]
    menu.categories.forEach((category) => pills.push(pill(category.id, category.name)))
    if (menu.combos.length) pills.push(pill("combos", this.t("combos")))

    const items = menu.items.filter((item) => this.category === "all" || this.category === item.category_id)
    const combos = menu.combos.filter(() => this.category === "all" || this.category === "combos")

    // Same layout as the online register: a category rail beside the items from md
    // up (every category visible, nothing scrolls sideways), wrapping chips on phones.
    return `
      <div class="flex flex-col md:flex-row flex-1 min-h-0">
        <nav data-category-rail aria-label="${esc(this.t("categories"))}"
             class="flex flex-wrap gap-2 px-4 py-3 border-b border-gray-200 bg-white shrink-0 max-h-36 overflow-y-auto md:flex-col md:flex-nowrap md:w-44 md:max-h-none md:px-2 md:py-2 md:border-b-0 md:border-e">${pills.join("")}</nav>
        <div class="overflow-y-auto flex-1 min-w-0 touch-manipulation p-4">
          <div class="grid grid-cols-2 lg:grid-cols-3 xl:grid-cols-5 2xl:grid-cols-6 gap-3">
            ${items.map((item) => this.itemCardHtml(item)).join("")}
            ${combos.map((combo) => this.comboCardHtml(combo)).join("")}
          </div>
        </div>
      </div>`
  }

  itemCardHtml(item) {
    const promo = item.promo
    const price = promo
      ? `<p class="mt-1 flex items-baseline gap-1.5 tabular-nums">${promo.discount_cents > 0 ? `<span class="text-xs text-gray-400 line-through">${formatMoney(promo.list_price_cents ?? item.price_cents)}</span>` : ""}<span class="text-rose-700 font-bold">${formatMoney(promo.promo_price_cents ?? item.price_cents - promo.discount_cents)}</span>${promo.modifier_name ? `<span class="text-[11px] font-semibold text-rose-700">${esc(this.t("only_choice", { choice: promo.modifier_name }))}</span>` : ""}</p>`
      : `<p class="text-amber-700 font-bold mt-1 tabular-nums">${formatMoney(item.price_cents)}</p>`
    const label = item.modifier_groups.length ? this.t("customize") : this.t("add")

    return `
      <div class="rounded-2xl border ${promo ? "border-rose-300 bg-rose-50/40" : "border-gray-200 bg-white"} p-3 flex flex-col">
        <p class="font-semibold text-sm leading-tight flex-1 text-gray-900">${esc(item.name)}</p>
        ${price}
        <button type="button" data-act="add-item" data-id="${esc(item.id)}" class="mt-2 w-full ${BTN_ACCENT}">${esc(label)}</button>
      </div>`
  }

  comboCardHtml(combo) {
    return `
      <div class="rounded-2xl border border-amber-200 bg-amber-50/50 p-3 flex flex-col">
        <p class="font-semibold text-sm flex-1 text-gray-900">${esc(combo.name)}</p>
        <p class="text-amber-700 font-bold mt-1 tabular-nums">${formatMoney(combo.price_cents)}</p>
        <button type="button" data-act="add-combo" data-id="${esc(combo.id)}" class="mt-2 w-full ${BTN_ACCENT}">${esc(this.t("add"))}</button>
      </div>`
  }

  cartHtml() {
    const lines = this.cart.lines
    this.applyOffers()
    const totals = this.cartTotals()
    const empty = lines.length === 0
    const isTable = this.cart.order_type === "table"
    const isDelivery = this.cart.order_type === "delivery"
    const toggle = (type, label) => {
      const active = this.cart.order_type === type
      const classes = active ? "bg-gray-900 text-white border-gray-900" : "bg-white text-gray-700 border-gray-200"
      return `<button type="button" data-act="order-type" data-type="${type}" class="flex-1 min-h-10 rounded-xl border text-sm font-semibold ${classes}">${esc(label)}</button>`
    }

    return `
      <div class="px-4 py-3 flex justify-between items-center gap-3 shrink-0 bg-white border-b border-stone-200/80">
        <h2 class="font-semibold text-gray-900">${esc(this.t("cart_title"))}</h2>
        <button type="button" data-act="clear-cart" class="text-xs font-semibold text-gray-600 hover:text-gray-900 ${empty ? "invisible" : ""}">${esc(this.t("clear"))}</button>
      </div>
      <div class="flex-1 min-h-0 overflow-y-auto" data-cart-lines>
        ${empty ? `<p class="text-center text-sm text-gray-500 py-10 px-4">${esc(this.t("cart_empty"))}</p>` : lines.map((line) => this.lineHtml(line)).join("")}
      </div>
      <div class="px-3 py-3 space-y-2.5 shrink-0 bg-white border-t border-stone-200/80">
        <div class="flex gap-2">${toggle("pickup", this.t("order_type_pickup"))}${toggle("table", this.t("order_type_table"))}${toggle("delivery", this.t("order_type_delivery"))}</div>
        ${isDelivery ? this.deliveryFieldsHtml() : ""}
        ${this.pickupCustomerFields() ? this.customerFieldsHtml() : ""}
        ${isTable ? this.tableFieldHtml() : ""}
        <input type="text" data-field="notes" value="${esc(this.cart.notes)}" placeholder="${esc(this.t("order_notes"))}" class="${INPUT}">
        <div data-cart-totals class="space-y-2.5">${this.cartTotalsHtml(totals, empty)}</div>
      </div>`
  }

  cartTotalsHtml(totals, empty) {
    return `
        <dl class="text-sm space-y-1 tabular-nums">
          <div class="flex justify-between text-gray-600"><dt>${esc(this.t("subtotal"))}</dt><dd>${formatMoney(totals.subtotal_cents)}</dd></div>
          ${totals.discount_cents > 0 ? `<div class="flex justify-between text-rose-700"><dt>${esc(this.t("discount"))}</dt><dd>-${formatMoney(totals.discount_cents)}</dd></div>` : ""}
          ${totals.tax_cents > 0 ? `<div class="flex justify-between text-gray-600"><dt>${esc(this.t("tax"))}</dt><dd>${formatMoney(totals.tax_cents)}</dd></div>` : ""}
          ${totals.delivery_fee_cents > 0 ? `<div class="flex justify-between text-gray-600"><dt>${esc(this.t("delivery_fee"))}</dt><dd>${formatMoney(totals.delivery_fee_cents)}</dd></div>` : ""}
          <div class="flex justify-between font-bold text-gray-900 text-base"><dt>${esc(this.t("total"))}</dt><dd>${formatMoney(totals.total_cents)}</dd></div>
        </dl>
        <button type="button" data-act="open-payment" class="w-full ${BTN_DARK} !rounded-full !py-3" ${empty ? "disabled" : ""}>${esc(this.t("charge", { amount: formatMoney(totals.total_cents) }))}</button>`
  }

  // Typing the fee changes the total; redraw only the totals so the field keeps focus.
  refreshCartTotals() {
    const box = this.region("cart")?.querySelector("[data-cart-totals]")
    if (box) box.innerHTML = this.cartTotalsHtml(this.cartTotals(), this.cart.lines.length === 0)
  }

  // Numbered buttons when the branch has a table count (one tap, no typing in a
  // rush); the old free-text box when it does not.
  tableFieldHtml() {
    const count = parseInt(this.snapshot.location?.table_count, 10)
    if (count > 0) {
      const busy = this.busyTables()
      const buttons = Array.from({ length: count }, (_, i) => {
        const n = String(i + 1)
        const on = String(this.cart.table_number) === n
        const holder = busy[n]
        const look = on
          ? "bg-stone-900 text-white border-stone-900"
          : holder
            ? "bg-amber-50 text-amber-900 border-amber-300 hover:bg-amber-100"
            : "bg-white text-stone-700 border-stone-200 hover:bg-stone-100"
        const title = holder ? ` title="${esc(this.t("table_busy_hint", { number: holder }))}"` : ""
        const dot = holder ? `<span class="block mx-auto mt-0.5 w-1.5 h-1.5 rounded-full ${on ? "bg-amber-300" : "bg-amber-500"}"></span>` : ""
        return `<button type="button" data-act="pick-table" data-value="${n}"${title} class="min-h-10 rounded-xl border text-sm font-semibold tabular-nums transition-colors ${look}">${n}${dot}</button>`
      }).join("")
      return `<div class="grid grid-cols-5 gap-1.5 max-h-40 overflow-y-auto">${buttons}</div>`
    }
    return `<input type="text" inputmode="numeric" data-field="table_number" value="${esc(this.cart.table_number)}" placeholder="${esc(this.t("table_number"))}" class="${INPUT}" data-controller="arabic-numerals" data-action="input->arabic-numerals#normalize">`
  }

  // { "5" => "#12" } for every table that already holds an order, as far as this
  // register can know: what was open on the server at the last snapshot, plus what
  // this register has seated offline and not yet synced. Other registers seating
  // tables during the outage cannot be seen, which is why this only warns; the
  // server accepts a clash on sync and shows both orders on the floor plan.
  busyTables() {
    const busy = {}
    const handoffId = this.cart.server_order_id ? String(this.cart.server_order_id) : null
    for (const [n, holder] of Object.entries(this.snapshot.busy_tables || {})) {
      // The online draft this cart was carried over from is this same sale.
      if (handoffId && String(holder.id) === handoffId) continue
      // label is "#12", or "Draft" for an order not placed (so not numbered) yet;
      // a snapshot cached before labels existed only has the number.
      busy[String(n)] = holder.label || `#${holder.number}`
    }
    // Every offline order is paid when it is rung up, so where the branch frees a
    // table on payment none of them holds one. A snapshot cached before the setting
    // existed has no flag: keep the old rule (they hold their table).
    if (this.snapshot.location?.free_table_on_payment === true) return busy
    for (const order of this.orders) {
      if (order.order_type === "table" && order.table_number) busy[String(order.table_number)] = order.offline_number
    }
    return busy
  }

  pickTable(value) {
    const changed = String(this.cart.table_number) !== value
    this.cart.table_number = value
    this.draw("cart")
    const holder = this.busyTables()[value]
    if (changed && holder) this.toast(this.t("table_busy_warning", { table: value, number: holder }), "alert")
  }

  // Pickup and dine-in offer the same name + phone fields here unless the branch
  // turned the customer off for that type (Location#customer_mode_for), but never
  // require them, whatever the branch's mode: an outage must not hold up the queue.
  pickupCustomerFields() {
    const type = this.cart.order_type
    if (type !== "pickup" && type !== "table") return false
    const mode = this.snapshot.location?.[`${type}_customer_mode`]
    return mode !== undefined && mode !== "off"
  }

  customerFieldsHtml() {
    const { customer_name: name, customer_phone: phone } = this.cart
    return `
      <input type="text" data-field="customer_name" value="${esc(name)}" placeholder="${esc(this.t("customer_name"))}" class="${INPUT}">
      <input type="text" inputmode="tel" data-field="customer_phone" value="${esc(phone)}" placeholder="${esc(this.t("customer_phone"))}" class="${INPUT}" data-controller="arabic-numerals" data-action="input->arabic-numerals#normalize">`
  }

  deliveryFieldsHtml() {
    const { delivery_address: address, delivery_fee: fee } = this.cart
    return `
      ${this.customerFieldsHtml()}
      <input type="text" data-field="delivery_address" value="${esc(address)}" placeholder="${esc(this.t("delivery_address"))}" class="${INPUT}">
      <label class="flex items-center gap-2">
        <span class="text-sm font-semibold text-gray-700 shrink-0">${esc(this.t("delivery_fee"))}</span>
        <input type="text" inputmode="decimal" data-field="delivery_fee" value="${esc(fee)}" placeholder="${esc(this.t("delivery_fee_placeholder"))}" class="${INPUT} tabular-nums" data-controller="arabic-numerals" data-action="input->arabic-numerals#normalize">
      </label>`
  }

  lineHtml(line) {
    const mods = modifierLabels(line.modifiers).map((label) => `<p class="text-xs text-gray-500">+ ${esc(label)}</p>`).join("")
    const note = line.notes ? `<p class="text-xs text-gray-500 italic">${esc(line.notes)}</p>` : ""
    const promo = line.promo_discount_cents ? `<p class="text-xs text-rose-700">${esc(line.promo_label || "")}</p>` : ""
    const offer = line.offer_discount_cents
      ? `<p class="flex justify-between gap-2 text-xs text-rose-700"><span>${esc(line.offer_label)}</span><span class="tabular-nums">-${formatMoney(line.offer_discount_cents)}</span></p>`
      : ""
    const round = "w-9 h-9 rounded-full border border-gray-200 bg-white text-lg leading-none hover:bg-gray-50"

    const added = line.uid === this.addedUid
    const rowClass = added ? "bg-amber-50 ring-2 ring-inset ring-amber-400" : "bg-white/60"

    return `
      <div data-uid="${esc(line.uid)}" class="px-3 py-2.5 border-b border-stone-200/80 ${rowClass}">
        <div class="flex justify-between gap-2">
          <p class="font-semibold text-sm text-gray-900">${esc(line.name)}</p>
          <p class="text-sm tabular-nums text-gray-900">${formatMoney(lineTotal(line))}</p>
        </div>
        ${mods}${note}${promo}${offer}
        <div class="flex items-center gap-2 mt-1.5">
          <button type="button" data-act="qty" data-uid="${esc(line.uid)}" data-delta="-1" class="${round}" aria-label="-">−</button>
          <span class="w-6 text-center text-sm font-semibold tabular-nums">${line.quantity}</span>
          <button type="button" data-act="qty" data-uid="${esc(line.uid)}" data-delta="1" class="${round}" aria-label="+">+</button>
          <button type="button" data-act="remove" data-uid="${esc(line.uid)}" class="ms-auto text-xs font-semibold text-red-600 hover:text-red-800">${esc(this.t("remove"))}</button>
        </div>
      </div>`
  }

  modalHtml() {
    if (!this.modal) return ""
    const frame = (inner) => `
      <div class="fixed inset-0 bg-gray-900/40 backdrop-blur-sm flex items-center justify-center z-50 p-4">
        <div class="bg-white rounded-2xl border border-gray-200 p-6 max-w-md w-full text-gray-900 max-h-[90vh] overflow-y-auto">${inner}</div>
      </div>`

    if (this.modal.kind === "modifiers") return frame(this.modifierModalHtml(this.modal.item))
    if (this.modal.kind === "payment") return frame(this.paymentModalHtml())
    if (this.modal.kind === "orders") return frame(this.ordersModalHtml())
    if (this.modal.kind === "upsell") return frame(this.upsellModalHtml())
    return ""
  }

  // Same layout and live prices as the online modal (pos/_modifier_modal):
  // every choice shows the full item price, via modifier-pricing.
  modifierModalHtml(item) {
    const config = {
      base_cents: item.price_cents,
      groups: item.modifier_groups.map((group) => ({
        id: group.id,
        multi_select: group.multi_select,
        max_selections: group.max_selections || null,
        modifiers: group.modifiers.map((m) => ({ id: m.id, price_adjustment_cents: m.price_adjustment_cents }))
      })),
      promos: (item.promos || (item.promo ? [item.promo] : [])).map((promo) => ({
        modifier_id: promo.modifier_id || null,
        discount_cents: promo.discount_cents
      }))
    }

    const groups = item.modifier_groups
      .map((group) => {
        if (group.split_count) return this.splitGroupHtml(group)
        const showsPrices = groupShowsPrices(group, config.promos)
        const options = group.modifiers
          .map((m) => {
            const input = group.multi_select
              ? `<input type="checkbox" data-modifier-option data-group="${esc(group.id)}" value="${esc(m.id)}" class="rounded border-gray-300 text-amber-600">`
              : `<input type="radio" data-modifier-option name="group-${esc(group.id)}" data-group="${esc(group.id)}" value="${esc(m.id)}" class="border-gray-300 text-amber-600">`
            const price = showsPrices ? `<span class="flex items-baseline gap-1.5 tabular-nums" data-modifier-price="${esc(m.id)}"></span>` : ""
            return `<label class="flex items-center gap-3 min-h-12 px-3 text-sm cursor-pointer rounded-xl border border-transparent hover:bg-white has-[:checked]:bg-amber-50 has-[:checked]:border-amber-400">${input}<span class="flex-1 font-medium">${esc(m.name)}</span>${price}</label>`
          })
          .join("")
        return `
          <fieldset class="mb-4 rounded-2xl border border-gray-200 bg-gray-50/80 p-3 space-y-1.5">
            <legend class="text-sm font-semibold px-1">${esc(group.name)}${group.required ? ' <span class="text-red-600">*</span>' : ""}${group.multi_select && group.max_selections ? ` <span class="text-xs font-medium text-gray-500">(${esc(this.t("up_to", { count: group.max_selections }))})</span>` : ""}</legend>
            ${options}
          </fieldset>`
      })
      .join("")

    return `
      <div data-controller="modifier-pricing split-choice" data-modifier-pricing-config-value="${esc(JSON.stringify(config))}" data-action="change->modifier-pricing#refresh">
        <h3 class="text-xl font-bold tracking-tight">${esc(item.name)}</h3>
        <p class="mt-1 mb-4 flex items-baseline gap-2 tabular-nums" data-modifier-pricing-target="total"></p>
        ${groups}
        <input type="text" data-modal-notes placeholder="${esc(this.t("kitchen_notes"))}" class="${INPUT} mb-2">
        <p data-modal-error class="text-sm text-red-600 mb-2 hidden"></p>
        <div class="flex gap-2">
          <button type="button" data-act="confirm-modifiers" class="flex-1 ${BTN_ACCENT}">${esc(this.t("add_to_order"))} · <span class="tabular-nums" data-modifier-pricing-target="buttonTotal"></span></button>
          <button type="button" data-act="close-modal" class="flex-1 ${BTN_PLAIN}">${esc(this.t("cancel"))}</button>
        </div>
      </div>`
  }

  // A split group: the cashier spreads the meal's pieces across the options
  // (4 hot + 8 cold of 12). Same markup and split-choice controller as the
  // online till (pos/_split_choice_group): with two options, typing one fills
  // the other with the rest.
  splitGroupHtml(group) {
    const button = "text-xs font-semibold text-amber-800 px-3 py-1.5 rounded-xl border border-amber-200 hover:bg-amber-50"
    const step = "h-10 w-10 rounded-xl border border-gray-200 text-lg font-bold text-gray-700 hover:bg-gray-50"
    const rows = group.modifiers
      .map((m) => {
        const id = `offline_split_${m.id}`
        return `
          <div class="flex items-center gap-3 min-h-12 px-3 rounded-xl bg-white border border-gray-200">
            <label for="${esc(id)}" class="flex-1 text-sm font-medium">${esc(m.name)}</label>
            <button type="button" class="${step}" data-action="split-choice#step" data-split-for="${esc(id)}" data-delta="-1">−</button>
            <span class="w-20 shrink-0"><input type="text" id="${esc(id)}" inputmode="numeric" autocomplete="off" placeholder="0" data-split-count data-split-group="${esc(group.id)}" data-modifier="${esc(m.id)}" class="${INPUT} text-center text-lg font-bold tabular-nums" data-controller="arabic-numerals" data-action="input->arabic-numerals#normalize input->split-choice#type"></span>
            <button type="button" class="${step}" data-action="split-choice#step" data-split-for="${esc(id)}" data-delta="1">+</button>
          </div>`
      })
      .join("")
    const quick = group.modifiers
      .map((m) => `<button type="button" class="${button}" data-action="split-choice#all" data-split-for="offline_split_${esc(m.id)}">${esc(this.t("split_all", { option: m.name }))}</button>`)
      .join("")
    const half = group.modifiers.length === 2 ? `<button type="button" class="${button}" data-action="split-choice#half">${esc(this.t("split_half"))}</button>` : ""
    return `
      <fieldset class="mb-4 rounded-2xl border border-gray-200 bg-gray-50/80 p-3 space-y-2 data-[split-invalid=true]:border-red-400 data-[split-invalid=true]:bg-red-50" data-split-choice-target="group" data-split-total="${group.split_count}">
        <legend class="text-sm font-semibold px-1">${esc(group.name)} <span class="text-xs font-medium text-gray-500">(${esc(this.t("split_total", { count: group.split_count }))})</span></legend>
        ${rows}
        <div class="flex flex-wrap items-center gap-2 pt-1">${quick}${half}
          <span class="ms-auto text-xs font-semibold text-gray-600 tabular-nums" role="status" data-split-status data-done-text="${esc(this.t("split_done"))}" data-left-text="${esc(this.labelsValue.split_left || "")}"></span>
        </div>
      </fieldset>`
  }

  // The same methods as the online payment popup (pos/_payment_modal): cash,
  // InstaPay, Vodafone Cash, and a staff meal when the snapshot has staff and a
  // treasury to pay it from.
  paymentMethods() {
    const methods = ["cash", "instapay", "vodafone_cash"]
    if (this.snapshot.staff_meal?.staff?.length) methods.push("staff_deduction")
    return methods
  }

  methodLabel(method) {
    return this.labelsValue.payment_methods?.[method] || method
  }

  paymentModalHtml() {
    const totals = this.cartTotals()
    const total = totals.total_cents
    const method = this.modal.method || "cash"
    const tabs = this.paymentMethods()
      .map((value) => {
        const active = value === method
        return `<button type="button" data-act="pay-method" data-value="${value}" aria-pressed="${active}" class="${active ? BTN_DARK : BTN_PLAIN} !px-2 text-sm">${esc(this.methodLabel(value))}</button>`
      })
      .join("")

    return `
      <div class="flex justify-between items-center mb-4">
        <h3 class="text-xl font-bold tracking-tight">${esc(this.t("payment_title"))}</h3>
        <button type="button" data-act="close-modal" class="text-gray-500 hover:text-gray-900 text-2xl leading-none w-10 h-10 rounded-xl hover:bg-gray-100" aria-label="${esc(this.t("close"))}">×</button>
      </div>
      <p class="text-2xl font-bold text-green-700 ${totals.delivery_fee_cents > 0 ? "mb-1" : "mb-4"} tabular-nums">${esc(this.t("total"))}: ${formatMoney(total)}</p>
      ${totals.delivery_fee_cents > 0 ? `<p class="text-sm text-gray-600 mb-4 tabular-nums">${esc(this.t("delivery_fee"))}: ${formatMoney(totals.delivery_fee_cents)}</p>` : ""}
      <div class="grid grid-cols-2 gap-2 mb-4">${tabs}</div>
      ${this.paymentBodyHtml(method, total)}
      <p data-modal-error class="text-sm text-red-600 mt-2 hidden"></p>
      <button type="button" data-act="confirm-payment" class="w-full mt-4 ${BTN_ACCENT} !bg-green-700 hover:!bg-green-800">${esc(this.t("confirm_payment"))}</button>`
  }

  paymentBodyHtml(method, total) {
    if (method === "cash") {
      const rounded = [10, 50, 100, 200]
        .map((step) => Math.ceil(total / (step * 100)) * step * 100)
        .filter((value, index, all) => value > total && all.indexOf(value) === index)
      const quick = [total, ...rounded]
        .map((value) => `<button type="button" data-act="quick-cash" data-cents="${value}" class="${BTN_PLAIN} flex-1 tabular-nums">${formatMoney(value)}</button>`)
        .join("")
      return `
        <label class="block text-xs font-semibold text-gray-600 mb-1.5">${esc(this.t("cash_tendered"))}</label>
        <input type="text" inputmode="decimal" data-field="tendered" value="${(total / 100).toFixed(2)}" class="${INPUT} text-2xl text-center min-h-14" data-controller="arabic-numerals" data-action="input->arabic-numerals#normalize">
        <div class="flex flex-wrap gap-2 mt-3">${quick}</div>
        <p class="mt-3 text-sm text-gray-700">${esc(this.t("change_due"))}: <strong data-change-due class="tabular-nums">0.00</strong></p>`
    }

    if (method === "staff_deduction") {
      const { staff, treasury_name: treasury } = this.snapshot.staff_meal
      const options = staff
        .map((user) => `<option value="${user.id}" ${String(user.id) === String(this.modal.staffUserId) ? "selected" : ""}>${esc(user.name)}</option>`)
        .join("")
      return `
        <label class="block text-xs font-semibold text-gray-600 mb-1.5">${esc(this.t("staff_meal_member"))}</label>
        <select data-field="staff_meal_user_id" class="${INPUT} appearance-none w-full">
          <option value="">${esc(this.t("select_staff_member"))}</option>${options}
        </select>
        <p class="mt-3 text-sm text-gray-600">${esc(this.t("staff_meal_amount"))}: <strong class="tabular-nums">${formatMoney(total)}</strong></p>
        <p class="text-xs text-gray-500 mt-1">${esc(this.t("staff_meal_from_treasury", { name: treasury }))}</p>`
    }

    // InstaPay / Vodafone Cash: the transfer is for the total, no change.
    return `<p class="text-sm text-gray-700">${esc(this.t("amount_to_receive"))}: <strong class="tabular-nums">${formatMoney(total)}</strong> · ${esc(this.methodLabel(method))}</p>`
  }

  ordersModalHtml() {
    const rows = [...this.orders].reverse().map((order) => this.orderRowHtml(order)).join("")
    return `
      <div class="flex justify-between items-center mb-4">
        <h3 class="text-xl font-bold tracking-tight">${esc(this.t("orders_title"))}</h3>
        <button type="button" data-act="close-modal" class="text-gray-500 hover:text-gray-900 text-2xl leading-none w-10 h-10 rounded-xl hover:bg-gray-100" aria-label="${esc(this.t("close"))}">×</button>
      </div>
      ${rows || `<p class="text-sm text-gray-500">${esc(this.t("no_orders"))}</p>`}
      ${this.online && this.orders.length ? `<button type="button" data-act="sync-now" data-retry="1" class="w-full mt-3 ${BTN_PLAIN}">${esc(this.t("sync_now"))}</button>` : ""}`
  }

  orderRowHtml(order) {
    const time = new Date(order.created_at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })
    const rejected = order.sync?.status === "rejected"
    const status = (kind, label) => {
      const jobs = (order.jobs || []).filter((job) => job.kind === kind)
      if (jobs.length === 0) return ""
      const failed = jobs.some((job) => job.status === "failed")
      const done = jobs.every((job) => job.status === "sent")
      const text = failed ? this.t("print_failed") : done ? this.t("printed") : this.t("printing")
      const color = failed ? "text-red-600" : done ? "text-emerald-700" : "text-gray-500"
      return `<span class="text-xs ${color}">${esc(label)}: ${esc(text)}</span>`
    }

    return `
      <div class="border border-gray-200 rounded-xl p-3 mb-2">
        <div class="flex justify-between gap-2">
          <p class="font-semibold text-sm">${esc(order.offline_number)} <span class="text-gray-500 font-normal">${esc(time)}</span></p>
          <p class="text-sm tabular-nums">${formatMoney(order.totals.total_cents)}</p>
        </div>
        ${rejected ? `<p class="text-xs text-red-600 mt-1">${esc(order.sync.error)}</p>` : ""}
        <div class="flex flex-wrap gap-x-3 mt-1">${status("receipt", this.t("reprint_receipt"))}${status("tickets", this.t("reprint_tickets"))}</div>
        <div class="flex gap-2 mt-2">
          <button type="button" data-act="reprint" data-uuid="${esc(order.client_uuid)}" data-kind="receipt" class="${BTN_PLAIN} !min-h-9 !px-3">${esc(this.t("reprint"))} · ${esc(this.t("reprint_receipt"))}</button>
          <button type="button" data-act="reprint" data-uuid="${esc(order.client_uuid)}" data-kind="tickets" class="${BTN_PLAIN} !min-h-9 !px-3">${esc(this.t("reprint"))} · ${esc(this.t("reprint_tickets"))}</button>
        </div>
      </div>`
  }

  toast(message, type = "notice") {
    const holder = this.region("toasts")
    if (!holder) return
    const classes = type === "alert" ? "bg-red-50 border-red-200 text-red-900" : "bg-emerald-50 border-emerald-200 text-emerald-900"
    const el = document.createElement("div")
    el.className = `pointer-events-auto rounded-2xl border px-4 py-3 text-sm font-medium shadow-lg ${classes}`
    el.textContent = message
    holder.appendChild(el)
    setTimeout(() => el.remove(), 4500)
  }

  // ── Events ────────────────────────────────────────────────────────────────

  handleClick(event) {
    const target = event.target.closest("[data-act]")
    if (!target || !this.element.contains(target)) return

    const { act, id, uid, value, type, delta, cents, uuid: orderUuid, kind } = target.dataset
    switch (act) {
      case "category": {
        // The menu redraws from scratch; keep the rail where the cashier left it,
        // or picking a category low in a long list jumps the rail back to the top.
        const railTop = this.region("menu")?.querySelector("[data-category-rail]")?.scrollTop || 0
        this.category = value
        this.draw("menu")
        const rail = this.region("menu")?.querySelector("[data-category-rail]")
        if (rail) rail.scrollTop = railTop
        break
      }
      case "add-item": this.addItem(id); break
      case "add-combo": this.addCombo(id); break
      case "qty": this.changeQuantity(uid, parseInt(delta, 10)); break
      case "remove": this.removeLine(uid); break
      case "pick-table": this.pickTable(value); break
      case "order-type": this.cart.order_type = type; this.draw("cart"); break
      case "clear-cart": this.forgetHandoff(); this.cart = this.emptyCart(); this.draw("cart"); break
      case "open-payment": this.openPayment(); break
      case "quick-cash": this.setTendered(parseInt(cents, 10)); break
      case "pay-method": this.setPaymentMethod(value); break
      case "confirm-payment": this.confirmPayment(); break
      case "confirm-modifiers": this.confirmModifiers(); break
      case "upsell-toggle": this.toggleUpsell(parseInt(value, 10)); break
      case "upsell-continue": this.continueUpsell(); break
      case "close-modal": this.closeModal(); break
      case "open-orders": this.modal = { kind: "orders" }; this.draw("modal"); break
      case "reprint": this.reprint(orderUuid, kind); break
      case "sync-now": this.runSync(target.dataset.retry === "1"); break
    }
  }

  handleInput(event) {
    const field = event.target.dataset.field
    if (field === "table_number") this.cart.table_number = event.target.value
    if (field === "notes") this.cart.notes = event.target.value
    if (field === "customer_name") this.cart.customer_name = event.target.value
    if (field === "customer_phone") this.cart.customer_phone = event.target.value
    if (field === "delivery_address") this.cart.delivery_address = event.target.value
    if (field === "delivery_fee") {
      this.cart.delivery_fee = event.target.value
      this.refreshCartTotals()
    }
    if (field === "tendered") this.updateChangeDue()
    if (field === "staff_meal_user_id" && this.modal) this.modal.staffUserId = event.target.value
  }

  // ── Cart ──────────────────────────────────────────────────────────────────

  emptyCart() {
    return { lines: [], order_type: "pickup", table_number: "", notes: "", customer_name: "", customer_phone: "", delivery_address: "", delivery_fee: "", server_order_id: null, server_order_number: null }
  }

  // ── Order carried over from the online register ──────────────────────────

  // Fills the cart with the order that was on the online register when the
  // internet dropped (saved by utils/offline_sync#saveHandoff). Each line is
  // priced from this register's own snapshot, exactly as if it had been tapped
  // here; a line whose item or combo the snapshot does not know is left out and
  // counted. The server draft's id rides along so the sync can discard it.
  async takeHandoff() {
    let handoff
    try {
      handoff = await getMeta("handoff")
    } catch {
      return null
    }
    if (!handoff) return null

    const stale = Date.now() - (handoff.saved_at || 0) > HANDOFF_MAX_AGE_MS
    if (stale || handoff.user_id !== this.snapshot.user?.id) {
      await deleteMeta("handoff").catch(() => {})
      return null
    }

    const cart = this.emptyCart()
    let missing = 0
    for (const row of handoff.items || []) {
      const line = this.handoffLine(row)
      if (line) cart.lines.push(line)
      else missing += 1
    }
    this.sortCartLines(cart.lines)
    if (cart.lines.length === 0) {
      await deleteMeta("handoff").catch(() => {})
      return null
    }

    const type = ["pickup", "table", "delivery"].includes(handoff.order_type) ? handoff.order_type : "pickup"
    Object.assign(cart, {
      order_type: type,
      table_number: handoff.table_number || "",
      notes: handoff.notes || "",
      customer_name: handoff.customer_name || "",
      customer_phone: handoff.customer_phone || "",
      delivery_address: handoff.delivery_address || "",
      delivery_fee: handoff.delivery_fee_cents > 0 ? (handoff.delivery_fee_cents / 100).toFixed(2) : "",
      server_order_id: handoff.server_order_id,
      server_order_number: handoff.order_number
    })
    this.cart = cart
    return { number: handoff.order_number, missing }
  }

  handoffLine(row) {
    const quantity = Math.max(1, parseInt(row.quantity, 10) || 1)
    const { items, combos } = this.snapshot.menu

    if (row.combo_id) {
      const combo = combos.find((candidate) => candidate.id === row.combo_id)
      if (!combo) return null
      return {
        uid: uuid(), menu_item_id: null, combo_id: combo.id, name: combo.name, quantity,
        unit_price_cents: combo.price_cents, tax_category: "food", notes: row.notes || null, modifiers: [],
        promo_id: null, promo_label: null, promo_discount_cents: 0, routing_ids: combo.menu_item_ids
      }
    }

    const item = items.find((candidate) => candidate.id === row.menu_item_id)
    if (!item) return null
    const choices = item.modifier_groups.flatMap((group) => group.modifiers)
    const counts = row.modifier_quantities || {}
    const modifiers = (row.modifier_ids || [])
      .map((id) => choices.find((modifier) => modifier.id === id))
      .filter(Boolean)
      .map((modifier) => ({
        id: modifier.id, name: modifier.name, price_adjustment_cents: modifier.price_adjustment_cents,
        quantity: counts[modifier.id] || 1
      }))
    const promo = this.promoFor(item, modifiers)
    return {
      uid: uuid(), menu_item_id: item.id, combo_id: null, name: item.name, kitchen_details: item.kitchen_details || null, quantity,
      unit_price_cents: item.price_cents, tax_category: item.tax_category, notes: row.notes || null, modifiers,
      promo_id: promo?.id || null, promo_label: promo?.label || null, promo_discount_cents: promo?.discount_cents || 0,
      routing_ids: [item.id]
    }
  }

  announceHandoff({ number, missing }) {
    this.toast(this.t("carried_over", { number }))
    if (missing) this.toast(this.t("carried_over_missing", { count: missing, number }), "alert")
  }

  // The carried-over order is done with (paid here, or thrown away by the cashier).
  forgetHandoff() {
    if (!this.cart.server_order_id) return
    deleteMeta("handoff").catch(() => {})
  }

  // Every basket change redraws the cart, so this is where the free pieces are
  // worked out. Paying uses what the cashier last saw, even if the offer has just
  // ended.
  applyOffers() {
    const categories = new Map(this.snapshot.menu.items.map((item) => [item.id, item.category_id]))
    applyCheapestFree(this.cart.lines, this.snapshot.cheapest_free_offers, (line) => categories.get(line.menu_item_id))
  }

  cartTotals() {
    return computeTotals(this.cart.lines, this.snapshot.tax_rates, this.deliveryFeeCents() || 0)
  }

  // The fee as typed (empty = free delivery); null when it is not an amount.
  // Only a delivery carries one, so switching type drops it from the total.
  deliveryFeeCents() {
    if (this.cart.order_type !== "delivery") return 0
    const text = (this.cart.delivery_fee || "").trim()
    if (!text) return 0
    return parseAmountToCents(text)
  }

  addItem(id) {
    const item = this.snapshot.menu.items.find((candidate) => candidate.id === id)
    if (!item) return
    if (item.modifier_groups.length) {
      this.modal = { kind: "modifiers", item }
      this.draw("modal")
      return
    }
    this.addLine(item, [], null)
  }

  // Same rule as Menus::ActivePromo: `promos` arrives in priority order, the
  // first that covers the whole item or a choice on this line wins. Older
  // snapshots only carry `promo` (whole-item).
  promoFor(item, modifiers) {
    if (!item.promos) return item.promo || null
    const chosen = new Set(modifiers.map((modifier) => modifier.id))
    return item.promos.find((promo) => !promo.modifier_id || chosen.has(promo.modifier_id)) || null
  }

  addLine(item, modifiers, notes) {
    const promo = this.promoFor(item, modifiers)
    const plain = modifiers.length === 0 && !notes
    const existing = plain && this.cart.lines.find((line) => line.menu_item_id === item.id && !line.notes && (line.modifiers || []).length === 0)
    let added = existing
    if (existing) {
      existing.quantity += 1
    } else {
      added = {
        uid: uuid(),
        menu_item_id: item.id,
        combo_id: null,
        name: item.name,
        kitchen_details: item.kitchen_details || null,
        quantity: 1,
        unit_price_cents: item.price_cents,
        tax_category: item.tax_category,
        notes,
        modifiers,
        promo_id: promo?.id || null,
        promo_label: promo?.label || null,
        promo_discount_cents: promo?.discount_cents || 0,
        routing_ids: [item.id]
      }
      this.cart.lines.push(added)
      this.sortCartLines(this.cart.lines)
    }
    this.showAdded(added)
  }

  // Lines are sorted, so the one an add landed on can be anywhere: highlight it (until
  // the next basket change) and scroll it to the middle of the basket — the same as
  // the online register (cart_scroll_controller.js).
  showAdded(line) {
    this.addedUid = line.uid
    this.draw("cart")
    const list = this.region("cart")?.querySelector("[data-cart-lines]")
    const row = list?.querySelector(`[data-uid="${line.uid}"]`)
    if (!list || !row) return
    const offset = row.getBoundingClientRect().top - list.getBoundingClientRect().top + list.scrollTop
    list.scrollTop = Math.max(0, offset - (list.clientHeight - row.offsetHeight) / 2)
  }

  // The basket, the saved order and every print list lines in one order, like
  // OrderItem.in_menu_order on the server: offers first (a line priced by a promo, or
  // a highlighted combo), then by menu category (the snapshot's category order),
  // A→Z by name inside each, the other combos last. The sort is stable, so two lines
  // of the same item keep the order they were added in.
  sortCartLines(lines) {
    const { items, categories, combos } = this.snapshot.menu
    const categoryRank = new Map(categories.map((category, index) => [category.id, index]))
    const itemCategory = new Map(items.map((item) => [item.id, item.category_id]))
    const highlighted = new Set((combos || []).filter((combo) => combo.highlighted).map((combo) => combo.id))
    // Groups: offers (-1) first like the register's rail, then each category, then
    // categories missing from the snapshot, then the other combos.
    const key = (line) => {
      const name = String(line.name || "").toLowerCase()
      if (line.promo_id || highlighted.has(line.combo_id)) return [-1, name]
      if (line.combo_id) return [categories.length + 1, name]
      const rank = categoryRank.get(itemCategory.get(line.menu_item_id))
      return [rank === undefined ? categories.length : rank, name]
    }
    lines.sort((a, b) => {
      const [rankA, nameA] = key(a)
      const [rankB, nameB] = key(b)
      if (rankA !== rankB) return rankA - rankB
      return nameA < nameB ? -1 : nameA > nameB ? 1 : 0
    })
    return lines
  }

  addCombo(id) {
    const combo = this.snapshot.menu.combos.find((candidate) => candidate.id === id)
    if (!combo) return
    const existing = this.cart.lines.find((line) => line.combo_id === combo.id)
    let added = existing
    if (existing) {
      existing.quantity += 1
    } else {
      added = {
        uid: uuid(),
        menu_item_id: null,
        combo_id: combo.id,
        name: combo.name,
        quantity: 1,
        unit_price_cents: combo.price_cents,
        tax_category: "food",
        notes: null,
        modifiers: [],
        promo_id: null,
        promo_label: null,
        promo_discount_cents: 0,
        routing_ids: combo.menu_item_ids
      }
      this.cart.lines.push(added)
      this.sortCartLines(this.cart.lines)
    }
    this.showAdded(added)
  }

  changeQuantity(uid, delta) {
    const line = this.cart.lines.find((candidate) => candidate.uid === uid)
    if (!line) return
    line.quantity = Math.max(1, line.quantity + delta)
    this.addedUid = null
    this.draw("cart")
  }

  removeLine(uid) {
    this.cart.lines = this.cart.lines.filter((line) => line.uid !== uid)
    this.addedUid = null
    this.draw("cart")
  }

  confirmModifiers() {
    const item = this.modal?.item
    if (!item) return
    const modal = this.region("modal")
    const error = modal.querySelector("[data-modal-error]")
    const picked = []

    for (const group of item.modifier_groups) {
      if (group.split_count) {
        // Every piece placed, or nothing is added: the same rule as the online
        // till and Orders::ResolveLine, since stock comes off these counts.
        const inputs = [...modal.querySelectorAll(`[data-split-group='${group.id}']`)]
        const counts = inputs.map((input) => [input.dataset.modifier, Number.parseInt(input.value, 10) || 0])
        if (counts.reduce((sum, [, n]) => sum + n, 0) !== group.split_count) {
          error.textContent = this.t("split_incomplete", { group: group.name, count: group.split_count })
          error.classList.remove("hidden")
          inputs[0]?.closest("fieldset")?.setAttribute("data-split-invalid", "true")
          inputs[0]?.focus()
          return
        }
        counts.filter(([, n]) => n > 0).forEach(([id, n]) => {
          const modifier = group.modifiers.find((candidate) => candidate.id === id)
          if (modifier) picked.push({ id: modifier.id, name: modifier.name, price_adjustment_cents: modifier.price_adjustment_cents, quantity: n })
        })
        continue
      }
      const checked = [...modal.querySelectorAll(`[data-group='${group.id}']:checked`)]
      if (group.required && checked.length === 0) {
        error.textContent = this.t("choose_required", { group: group.name })
        error.classList.remove("hidden")
        return
      }
      checked.forEach((input) => {
        const modifier = group.modifiers.find((candidate) => candidate.id === input.value)
        if (modifier) picked.push({ id: modifier.id, name: modifier.name, price_adjustment_cents: modifier.price_adjustment_cents })
      })
    }

    const notes = modal.querySelector("[data-modal-notes]").value.trim() || null
    this.closeModal()
    this.addLine(item, picked, notes)
  }

  closeModal() {
    this.modal = null
    this.draw("modal")
  }

  // ── Upsell ────────────────────────────────────────────────────────────────
  // The same popup as the online register (pos_upsell_controller.js), in front of
  // Pay: once per order, only when a rule matches. 1-4 tick, Enter or Esc carry
  // on: nothing ticked goes to payment; something ticked is added and the
  // cashier is back on the cart with the new total. Enter never adds by itself.
  offerUpsell() {
    if (this.cart.upsell_offered) return false
    this.cart.upsell_offered = true
    const menuIds = new Set(this.snapshot.menu.items.map((item) => item.id))
    const onMenu = (this.snapshot.upsell_rules || []).filter((rule) => menuIds.has(rule.menu_item_id))
    const suggestions = upsellSuggestions(onMenu, this.upsellLines(), this.snapshot.upsell_max_shown || undefined)
    if (suggestions.length === 0) return false

    this.cart.upsell_shown = suggestions.map((rule) => rule.id)
    this.modal = { kind: "upsell", suggestions, ticked: [] }
    this.draw("modal")
    this.region("modal")?.querySelector("[data-act='upsell-continue']")?.focus()
    return true
  }

  upsellLines() {
    return this.cart.lines.flatMap((line) => {
      const ids = line.combo_id
        ? this.snapshot.menu.combos.find((combo) => combo.id === line.combo_id)?.menu_item_ids || []
        : [line.menu_item_id]
      return ids.map((id) => ({ menu_item_id: id }))
    })
  }

  upsellModalHtml() {
    const { suggestions, ticked } = this.modal
    const rows = suggestions.map((rule, index) => {
      const on = ticked.includes(rule.id)
      return `
        <li>
          <button type="button" data-act="upsell-toggle" data-value="${index}" data-testid="offline-upsell-option" aria-pressed="${on}"
                  class="w-full flex items-center gap-3 rounded-2xl border px-3 py-2.5 text-start transition-colors ${on ? "border-emerald-400 bg-emerald-50" : "border-stone-200 hover:bg-stone-50"}">
            <kbd class="pos-key-hint shrink-0">${index + 1}</kbd>
            <span class="flex-1 min-w-0 text-sm font-medium">${esc(rule.label)}</span>
            <span class="text-sm tabular-nums text-stone-600" dir="ltr">+${esc(formatMoney(rule.price_cents))}</span>
            <span class="w-5 text-emerald-600 font-bold" aria-hidden="true">${on ? "✓" : ""}</span>
          </button>
        </li>`
    }).join("")
    return `
      <h3 class="text-base font-semibold">${esc(this.t("upsell_title"))}</h3>
      <p class="text-sm text-stone-500 mt-0.5 mb-3">${esc(this.t("upsell_hint"))}</p>
      <ul class="space-y-1.5" role="list">${rows}</ul>
      <div class="flex justify-end items-center gap-2 mt-5">
        <span class="me-auto text-xs text-stone-500">${esc(this.t("upsell_keys_hint"))}</span>
        <button type="button" data-act="upsell-continue" data-testid="offline-upsell-continue" class="${BTN_DARK}">${esc(this.t(ticked.length ? "upsell_add_to_order" : "upsell_continue"))}</button>
      </div>`
  }

  toggleUpsell(index) {
    const rule = this.modal?.kind === "upsell" && this.modal.suggestions[index]
    if (!rule) return
    const { ticked } = this.modal
    const at = ticked.indexOf(rule.id)
    at >= 0 ? ticked.splice(at, 1) : ticked.push(rule.id)
    this.draw("modal")
    this.region("modal")?.querySelector("[data-act='upsell-continue']")?.focus()
  }

  continueUpsell() {
    if (this.modal?.kind !== "upsell") return
    const { suggestions, ticked } = this.modal
    const accepted = suggestions.filter((rule) => ticked.includes(rule.id))
    this.cart.upsell_accepted = []
    for (const rule of accepted) {
      const item = this.snapshot.menu.items.find((candidate) => candidate.id === rule.menu_item_id)
      if (!item) continue
      const modifier = rule.modifier_id &&
        item.modifier_groups.flatMap((group) => group.modifiers).find((candidate) => candidate.id === rule.modifier_id)
      if (rule.modifier_id && !modifier) continue
      const modifiers = modifier ? [{ id: modifier.id, name: modifier.name, price_adjustment_cents: modifier.price_adjustment_cents }] : []
      this.addLine(item, modifiers, null)
      this.cart.upsell_accepted.push(rule.id)
    }
    this.modal = null
    this.draw("modal")
    this.draw("cart")
    // Something added: back on the cart for the new total; Charge again goes
    // straight to payment (offered once). Nothing added: on to payment.
    if (this.cart.upsell_accepted.length === 0) this.openPayment()
  }

  upsellKeydown(event) {
    if (this.modal?.kind !== "upsell" || event.isComposing) return
    if (event.key === "Enter" || event.key === "Escape") {
      event.preventDefault()
      return this.continueUpsell()
    }
    const byCode = event.code?.match(/^(?:Digit|Numpad)(\d)$/)
    let digit = byCode ? Number(byCode[1]) : "0123456789".indexOf(event.key)
    if (digit < 0) digit = "٠١٢٣٤٥٦٧٨٩".indexOf(event.key)
    if (digit >= 1 && digit <= this.modal.suggestions.length) {
      event.preventDefault()
      this.toggleUpsell(digit - 1)
    }
  }

  // ── Payment ───────────────────────────────────────────────────────────────

  openPayment() {
    if (this.cart.lines.length === 0) return
    if (this.cart.order_type === "table" && !this.cart.table_number.trim()) {
      this.toast(this.t("table_required"), "alert")
      return
    }
    if (this.cart.order_type === "delivery" && (!this.cleanPhone() || !this.cart.delivery_address.trim())) {
      this.toast(this.t("delivery_required"), "alert")
      return
    }
    if (this.deliveryFeeCents() === null) {
      this.toast(this.t("delivery_fee_invalid"), "alert")
      return
    }
    if (this.offerUpsell()) return
    this.modal = { kind: "payment", method: "cash", staffUserId: "" }
    this.draw("modal")
    this.updateChangeDue()
  }

  setPaymentMethod(method) {
    if (!this.modal || this.modal.kind !== "payment" || !this.paymentMethods().includes(method)) return
    this.modal.method = method
    this.draw("modal")
    this.updateChangeDue()
  }

  // Digits are already ASCII (the arabic-numerals controller sees to that while
  // typing); spaces and dashes in a phone number would stop it matching the customer
  // the system already has.
  cleanPhone() {
    return this.cart.customer_phone.replace(/[\s-]+/g, "")
  }

  tenderedInput() {
    return this.region("modal").querySelector("[data-field='tendered']")
  }

  setTendered(cents) {
    const input = this.tenderedInput()
    if (!input) return
    input.value = (cents / 100).toFixed(2)
    this.updateChangeDue()
  }

  updateChangeDue() {
    const input = this.tenderedInput()
    const out = this.region("modal").querySelector("[data-change-due]")
    if (!input || !out) return
    const tendered = parseAmountToCents(input.value)
    const change = tendered === null ? 0 : Math.max(0, tendered - this.cartTotals().total_cents)
    out.textContent = formatMoney(change)
  }

  async confirmPayment() {
    const total = this.cartTotals().total_cents
    const method = this.modal?.method || "cash"
    const error = this.region("modal").querySelector("[data-modal-error]")
    const fail = (message) => {
      error.textContent = message
      error.classList.remove("hidden")
    }

    let tendered = total
    let staffMealUserId = null
    if (method === "cash") {
      tendered = parseAmountToCents(this.tenderedInput().value)
      if (tendered === null || tendered < total) return fail(this.t("not_enough"))
    } else if (method === "staff_deduction") {
      staffMealUserId = this.modal.staffUserId
      if (!staffMealUserId) return fail(this.t("staff_required"))
    }

    const order = await this.saveOrder(tendered, method, staffMealUserId)
    this.forgetHandoff()
    this.cart = this.emptyCart()
    this.modal = null
    ;["cart", "modal", "header"].forEach((name) => this.draw(name))
    this.toast(this.t("saved", { number: order.offline_number }))
    this.enqueuePrint(order.client_uuid, "all")
  }

  async saveOrder(tenderedCents, paymentMethod = "cash", staffMealUserId = null) {
    const now = new Date()
    const dayKey = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`
    const number = await nextCounter(dayKey)
    const { snapshot, cart } = this
    // Every register counts from 1, so the register's code keeps the numbers apart.
    const register = snapshot.workstation?.code || (await deviceCode())
    // Delivery always carries the customer; pickup and dine-in only when the
    // field is offered and a phone was typed (Orders::SyncOfflineOrderService#order_customer).
    const withCustomer = cart.order_type === "delivery" || (this.pickupCustomerFields() && !!this.cleanPhone())

    const order = {
      client_uuid: uuid(),
      offline_number: `OFF-${register}${number}`,
      created_at: now.toISOString(),
      user_id: snapshot.user.id,
      location_id: snapshot.location?.id || null,
      workstation_id: snapshot.workstation?.id || null,
      drawer_session_id: snapshot.drawer_session_id || null,
      order_type: cart.order_type,
      table_number: cart.order_type === "table" ? cart.table_number.trim() : null,
      customer_name: withCustomer ? cart.customer_name.trim() || null : null,
      customer_phone: withCustomer ? this.cleanPhone() || null : null,
      delivery_address: cart.order_type === "delivery" ? cart.delivery_address.trim() : null,
      notes: cart.notes.trim() || null,
      // The online draft this order replaces, if it was carried over; the server
      // discards that draft when this order arrives so it is not sold twice.
      replaces_order_id: cart.server_order_id || null,
      items: cart.lines.map(({ uid: _uid, ...line }) => line),
      upsell: { shown: cart.upsell_shown || [], accepted: cart.upsell_accepted || [] },
      totals: this.cartTotals(),
      tendered_cents: tenderedCents,
      payment_method: paymentMethod,
      staff_meal_user_id: staffMealUserId ? Number(staffMealUserId) : null,
      jobs: [],
      sync: { status: "queued" }
    }
    // The tickets carry the order number, so they are built from the numbered record.
    order.jobs = this.buildJobs(order)

    await putOrder(order)
    this.orders = await allOrders()
    return order
  }

  // ── Printing ──────────────────────────────────────────────────────────────

  buildJobs(order) {
    const { printers, print, company, user, workstation } = this.snapshot
    const labels = this.labelsValue
    const base = { labels, rtl: print.rtl }
    const issuedBy = { cashier: user?.name, station: workstation?.name }
    const jobs = []
    const target = (printer) => ({ name: printer.name, connection: printer.connection, host: printer.host, port: printer.port })

    if (printers.receipt) {
      const bytes = buildReceipt(order, {
        ...base,
        restaurant: company.receipt_name,
        footer: print.footer,
        widthChars: widthCharsFor(printers.receipt.paper_width)
      })
      jobs.push({ key: "receipt", kind: "receipt", printer: target(printers.receipt), data: toBase64(bytes), status: "pending", attempts: 0 })
    }

    printers.stations.forEach((printer) => {
      const items = order.items.filter((line) => (line.routing_ids || []).some((id) => printer.menu_item_ids.includes(id)))
      if (items.length === 0) return
      const bytes = buildProductionTicket(order, items, printer.station, { ...base, ...issuedBy, widthChars: widthCharsFor(printer.paper_width) })
      jobs.push({ key: `station:${printer.id}`, kind: "tickets", printer: target(printer), data: toBase64(bytes), status: "pending", attempts: 0 })
    })

    if (printers.expo) {
      const bytes = buildProductionTicket(order, order.items, labels.pick_title, { ...base, ...issuedBy, widthChars: widthCharsFor(printers.expo.paper_width) })
      jobs.push({ key: "expo", kind: "tickets", printer: target(printers.expo), data: toBase64(bytes), status: "pending", attempts: 0 })
    }

    return jobs
  }

  // One job at a time, across orders, so two tickets never fight for a printer's
  // TCP connection.
  enqueuePrint(clientUuid, scope) {
    this.printChain = this.printChain.then(() => this.runJobs(clientUuid, scope)).catch(() => {})
  }

  async runJobs(clientUuid, scope) {
    const order = await getOrder(clientUuid)
    if (!order) return
    if ((order.jobs || []).length === 0) {
      this.toast(this.t("no_printer"), "alert")
      return
    }

    for (const job of order.jobs) {
      if (job.status === "sent") continue
      if (scope !== "all" && job.kind !== scope) continue

      job.status = "printing"
      await putOrder(order)
      this.refreshOrders(order)

      const outcome = await this.sendJob(job)
      job.status = outcome.ok ? "sent" : "failed"
      job.error = outcome.error || null
      await putOrder(order)
      this.refreshOrders(order)
      if (!outcome.ok) this.toast(`${job.printer.name}: ${this.t("print_failed")}`, "alert")
    }
  }

  async reprint(clientUuid, kind) {
    const order = await getOrder(clientUuid)
    if (!order) return
    order.jobs.filter((job) => job.kind === kind).forEach((job) => { job.status = "pending" })
    await putOrder(order)
    this.refreshOrders(order)
    this.enqueuePrint(clientUuid, kind)
  }

  refreshOrders(updated) {
    const index = this.orders.findIndex((order) => order.client_uuid === updated.client_uuid)
    if (index >= 0) this.orders[index] = updated
    if (this.modal?.kind === "orders") this.draw("modal")
  }

  async sendJob(job) {
    let lastError = null
    for (let attempt = 1; attempt <= PRINT_ATTEMPTS; attempt++) {
      try {
        await this.postToAgent(job)
        return { ok: true }
      } catch (error) {
        lastError = error
        if (attempt < PRINT_ATTEMPTS) await sleep(1000 * attempt)
      }
    }
    return { ok: false, error: lastError?.message || "Print failed" }
  }

  async postToAgent(job) {
    const { agent } = this.snapshot
    const { printer } = job
    const body = printer.connection === "usb"
      ? { connection: "usb", device: printer.host, data_base64: job.data }
      : { connection: "network", host: printer.host, port: printer.port, data_base64: job.data }

    const response = await this.agentFetch("/print", {
      method: "POST",
      headers: { "Content-Type": "application/json", ...(agent.token ? { "X-Print-Agent-Token": agent.token } : {}) },
      body: JSON.stringify(body)
    }, 15000)
    if (!response.ok) {
      const payload = await response.json().catch(() => ({}))
      throw new Error(payload.error || response.statusText)
    }
  }

  agentFetch(path, options = {}, timeoutMs = 3000) {
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), timeoutMs)
    return fetch(`${this.snapshot.agent.url}${path}`, { ...options, signal: controller.signal }).finally(() => clearTimeout(timer))
  }

  async checkAgent() {
    const { agent } = this.snapshot
    let ok = false
    try {
      const headers = agent.token ? { "X-Print-Agent-Token": agent.token } : {}
      const response = await this.agentFetch("/health", { headers })
      ok = response.ok
    } catch {
      ok = false
    }
    if (ok !== this.agentOk) {
      this.agentOk = ok
      this.draw("header")
    }
  }

  // ── Connection and sync ───────────────────────────────────────────────────

  async heartbeat() {
    const reachable = await isReachable()
    this.upStreak = reachable ? this.upStreak + 1 : 0

    if (reachable && !this.online && this.upStreak >= 2) {
      this.online = true
      ;["header", "banner"].forEach((name) => this.draw(name))
      await this.runSync(false)
    } else if (!reachable && this.online) {
      this.online = false
      ;["header", "banner"].forEach((name) => this.draw(name))
    }
  }

  async runSync(retryRejected) {
    if (this.syncing) return
    this.syncing = true
    this.syncNote = this.t("syncing")
    this.draw("banner")

    let result
    try {
      result = await syncQueuedOrders({ retryRejected })
    } catch {
      result = { synced: 0, rejected: 0, remaining: this.orders.length, authRequired: false }
    }

    this.orders = await allOrders()
    this.syncing = false

    const notes = []
    if (result.synced) notes.push(this.t("synced", { count: result.synced }))
    if (result.authRequired) notes.push(this.t("other_cashier_login"))
    const stuck = this.orders.filter((order) => order.sync?.status === "rejected").length
    if (stuck) notes.push(this.t("sync_failed", { count: stuck }))
    this.syncNote = notes.join(" ") || null

    ;["header", "banner"].forEach((name) => this.draw(name))
    if (this.modal?.kind === "orders") this.draw("modal")

    // Nothing left to deliver and nobody mid-order: hand the screen back to the
    // normal POS.
    if (this.online && this.orders.length === 0 && !result.authRequired && this.cart.lines.length === 0 && !this.modal) {
      setTimeout(() => {
        if (this.cart.lines.length === 0 && !this.modal) window.location.assign(this.posUrlValue)
      }, 1500)
    }
  }
}
