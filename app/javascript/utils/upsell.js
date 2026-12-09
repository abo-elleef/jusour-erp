// Which upsell suggestions to offer for a cart. Shared by the online register
// (controllers/pos_upsell_controller.js) and the offline one
// (controllers/offline_pos_controller.js), so both suggest the same things.
//
// rules: UpsellRule#pos_payload rows, already in list order.
// lines: [{ menu_item_id, category_id }] — one per item on the order; a combo
//        line contributes each of its items.
//
// A rule fires when the cart has something from its trigger categories or items
// (none listed: every order), unless the cart has something from its skip
// categories or already has the suggested item. At most `max` are returned, one
// per item and choice.
export const UPSELL_MAX_SHOWN = 4

export function upsellSuggestions(rules, lines, max = UPSELL_MAX_SHOWN) {
  if (!Array.isArray(rules) || !Array.isArray(lines) || lines.length === 0) return []

  const categories = new Set(lines.map((line) => line.category_id).filter(Boolean))
  const items = new Set(lines.map((line) => line.menu_item_id).filter(Boolean))
  const seen = new Set()
  const picked = []

  for (const rule of rules) {
    if (picked.length >= max) break
    const triggerCategories = rule.trigger_category_ids || []
    const triggerItems = rule.trigger_menu_item_ids || []
    const everyOrder = triggerCategories.length === 0 && triggerItems.length === 0
    const triggered = everyOrder ||
      triggerCategories.some((id) => categories.has(id)) ||
      triggerItems.some((id) => items.has(id))
    if (!triggered) continue
    if ((rule.skip_category_ids || []).some((id) => categories.has(id))) continue
    if (items.has(rule.menu_item_id)) continue

    const key = `${rule.menu_item_id}:${rule.modifier_id || ""}`
    if (seen.has(key)) continue
    seen.add(key)
    picked.push(rule)
  }
  return picked
}
