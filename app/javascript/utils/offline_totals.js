// The same money arithmetic Rails does for an order — Order#recalculate_totals!
// and Tax::CalculateService — so the total on an offline receipt is the total
// the server arrives at when the order syncs.
//
//   line     = (unit price + modifiers) × quantity
//   discount = promo markdown per unit × quantity, plus the line's free pieces
//              (offer_discount_cents, set by utils/cheapest_free.js)
//   tax      = Σ per line, per active rate of that line's tax category:
//              round(line × rate)          (rounded half up, rate a decimal)
//              then, with a discount, round(tax × (subtotal − discount) ÷ subtotal)
//   total    = subtotal − discount + tax + delivery fee
//
// Tax is done in integers: the rate arrives as a decimal string and a float would
// turn a legitimate .5 into .4999999.

// A split choice (4 hot of 12) carries its price once per piece, like
// OrderItem#modifier_total_cents; every other choice has quantity 1.
export function unitCents(line) {
  const modifiers = (line.modifiers || []).reduce((sum, m) => sum + (m.price_adjustment_cents || 0) * (m.quantity || 1), 0)
  return (line.unit_price_cents || 0) + modifiers
}

// The chosen options as people read them, like OrderItem#modifier_labels: on a
// split line every choice shows its count ("حار ×4", "بارد ×8"); a line with
// no split reads as before.
export function modifierLabels(modifiers) {
  const list = (modifiers || []).filter((m) => m && m.name)
  const counted = list.some((m) => (m.quantity || 1) > 1)
  return list.map((m) => (counted ? `${m.name} ×${m.quantity || 1}` : m.name))
}

export function lineTotal(line) {
  return unitCents(line) * (line.quantity || 0)
}

export function lineDiscount(line) {
  return (line.promo_discount_cents || 0) * (line.quantity || 0) + (line.offer_discount_cents || 0)
}

function parseRate(text) {
  const [whole, fraction = ""] = String(text).trim().split(".")
  return { numerator: BigInt(`${whole || "0"}${fraction}`), scale: 10n ** BigInt(fraction.length) }
}

// round(cents × rate), half up.
export function taxOn(cents, rateText) {
  const { numerator, scale } = parseRate(rateText)
  const product = BigInt(cents) * numerator
  return Number((product * 2n + scale) / (scale * 2n))
}

// The delivery fee is not taxed and not discounted, as on the server; it is in
// the total because the customer pays it with the order.
export function computeTotals(lines, taxRates, deliveryFeeCents = 0) {
  let subtotal = 0
  let discount = 0
  let tax = 0

  lines.forEach((line) => {
    const total = lineTotal(line)
    subtotal += total
    discount += lineDiscount(line)
    taxRates
      .filter((rate) => rate.tax_category === (line.tax_category || "food"))
      .forEach((rate) => {
        tax += taxOn(total, rate.rate)
      })
  })

  if (discount > 0 && subtotal > 0) {
    const net = BigInt(Math.max(subtotal - discount, 0))
    tax = Number((BigInt(tax) * net * 2n + BigInt(subtotal)) / (BigInt(subtotal) * 2n))
  }

  const fee = Math.max(0, deliveryFeeCents || 0)
  return { subtotal_cents: subtotal, discount_cents: discount, tax_cents: tax, delivery_fee_cents: fee, total_cents: subtotal - discount + tax + fee }
}

export function formatMoney(cents) {
  return (cents / 100).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })
}

// "12", "12.5", "١٢٫٥" → 1250. Returns null for anything that is not an amount.
export function parseAmountToCents(text) {
  const ascii = String(text)
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/٫/g, ".")
    .replace(/,/g, "")
    .trim()
  if (!/^\d+(\.\d{0,2})?$/.test(ascii)) return null

  return Math.round(parseFloat(ascii) * 100)
}
