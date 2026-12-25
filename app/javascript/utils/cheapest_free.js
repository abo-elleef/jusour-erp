import { unitCents } from "utils/offline_totals"

// "Take 3, the cheapest is free" (or a percentage off it) on the offline register: the same rule as
// Promos::CheapestFree on the server. Writes offer_id, offer_label and
// offer_discount_cents on every line.
//
//   categoryOf(line) — the line's menu category, null for a combo
export function applyCheapestFree(lines, offers, categoryOf, now = new Date()) {
  lines.forEach((line) => Object.assign(line, { offer_id: null, offer_label: null, offer_discount_cents: 0 }))

  const running = (offers || []).filter((offer) => new Date(offer.starts_at) <= now && new Date(offer.ends_at) >= now)
  running.forEach((offer) => {
    // A snapshot saved before offers had a percentage: the piece is free.
    const percent = offer.discount_percent ?? 100
    const eligible = lines.filter((line) =>
      !line.combo_id && !line.promo_discount_cents && unitCents(line) > 0 &&
      offer.category_ids.includes(categoryOf(line)) && !(offer.excluded_menu_item_ids || []).includes(line.menu_item_id))
    let left = Math.floor(eligible.reduce((sum, line) => sum + line.quantity, 0) / offer.set_size)
    // Array#sort is stable, so equal prices keep the cart's order.
    eligible.sort((a, b) => unitCents(a) - unitCents(b)).forEach((line) => {
      const free = Math.min(line.quantity, left)
      if (free === 0) return
      Object.assign(line, { offer_id: offer.id, offer_label: offer.name, offer_discount_cents: free * Math.floor((unitCents(line) * percent + 50) / 100) })
      left -= free
    })
  })
  return lines
}
