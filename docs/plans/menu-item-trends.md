# Menu item trends: what is rising, what is declining

Status: BUILT 2026-11-28 on feature/menu-item-trends (uncommitted). Built only from orders in this system (no Skysoft import). The local prod copy has very few SAQR item sales (28 units in November; the 45 completed orders on 2026-11-21 are item-less, zero-total delivery orders created in one burst), so the report opens in warm-up and fills in on its own.

## Goal

Every week (and every month) the owner sees which menu items are selling **more** or **less** than they usually do, which ones **stopped** selling, which are **new**, and which **never sell** — without being fooled by a slow week overall, a closed day, or tiny numbers.

## Decisions (proposed defaults — confirm before building)

1. **Orders counted:** the same completed orders as the Sales report (`Accounting::SalesReportService.orders_scope`), grouped by `business_date`, so units match the Sales report for the same range.
2. **Staff meals are left out** (orders with `staff_meal_user_id`). They are not customer demand. Side effect: units can be a little below the Sales report — the page says so in its footnote.
3. **Week starts Saturday**; a month is the calendar month. Only **complete** periods are compared (the running week is shown as "so far", never classified).
4. **Baseline** = average of the **4 weeks** before the current week (monthly view: the **3 months** before).
5. **Open day** = a business date with at least one completed order at that branch. Rates are units **per open day**, so a week with two closed days does not look like a decline.
6. **Judge on share of sales (mix), show units too.** An item is rising/declining when its share of all units moved, not just its count — a slow week overall moves every item, and that is not a trend.
7. **Thresholds** (constants, tuned after a few weeks of real data):
   - `MIN_UNITS_PER_DAY = 1.5` (about 10 a week) per open day — an item below this both before and now is "low volume", never rising/declining. Per open day, not per week, so a branch that opens fewer days is not judged on a smaller bar.
   - `CHANGE_PCT = 25` — mix must move ±25% relative to be flagged.
8. **Combos** get their own row (as in the Sales report), not split into their items. There are none in the data yet.
9. **Warm-up:** until the baseline has 4 complete weeks, the page shows a banner ("Trends need 4 weeks of sales; you have 1") and only the ranking for the current period plus **Not selling**. Classification turns on by itself.

## Buckets

| Bucket | Rule |
|---|---|
| Rising | baseline ≥ min, mix up ≥ 25% |
| Declining | baseline ≥ min, mix down ≥ 25% |
| Stopped | baseline ≥ min, 0 units this period |
| New | no sales in the baseline, sold this period |
| Not selling (`no_sales`) | `available` menu item with no sales in current, baseline or the running period |
| Steady | everything else (listed last) |
| Low volume | below the minimum both before and now, shown greyed |

## Where it hooks in (existing code)

- Neighbour report: **Menu engineering** (`Accounting::MenuEngineeringService`, `Admin::Accounting::MenuEngineeringController`). Same filters (branch, category), same class chips with counts, same CSV export, same nav entry style in `AccountingNav` (`permission: "accounting:reports"`, `feature: :menu`). The trends page sits right after it.
- Order scope: `Accounting::SalesReportService.orders_scope` + `Order.on_business_days`.
- Hub: appears in the Reports hub automatically through `accounting_report_items`.

## Build steps

### 1. Service `Accounting::MenuItemTrendsService`
- `new(period: "week" | "month", as_of: Date.current, location_id:, category_id:)`.
- One SQL query: `order_items` joined to the scoped orders (staff meals excluded), grouped by `menu_item_id`, `combo_id` and the period bucket (`date_trunc` on `business_date`, shifted so weeks start Saturday), summing quantity (units only: the report is about popularity, not money). Covers the current period + baseline + the 8 periods used for the sparkline.
- One query for open days per period (distinct `business_date` with completed orders).
- Builds a `Row` struct per item: units and units/day for current and baseline, mix % for both, change %, the 8-period series, bucket. `Result` carries rows, bucket counts, `warm_up?` and the number of complete periods available.

### 2. Page `Admin::Accounting::MenuTrendsController#index`
- Filters: Week / Month toggle, branch, category, bucket chip.
- Table: item, category, usual per day, this period per day, change, mix before → now, sparkline (inline SVG, 8 periods), bucket badge. Sorted by size of change.
- Warm-up banner; CSV export; ar + en locales; route `resources :menu_trends, only: [:index]`.

### 3. Specs
- `spec/services/accounting/menu_item_trends_service_spec.rb`: each bucket; overall slow week does not flag everything (mix rule); closed days normalised; staff meals and non-completed orders ignored; low volume never flagged; warm-up below 4 complete weeks; running week not classified; branch and category filters.
- `spec/requests/admin/accounting/menu_trends_spec.rb`: renders, permission gate, CSV.

### 4. Later (not in the first build)
- **Weekly digest** to owners: BUILT 2026-11-28 on feature/menu-trends-digest. `Accounting::MenuTrendsDigestJob` + `MenuTrendsMailer`, queued by `bin/rails accounting:menu_trends_digest`, run daily (only companies whose week starts today in their time zone). Active owners only, in the company's language, skipped when no item sold. Per-owner opt-out (`users.menu_trends_digest`) through a signed link that shows a button rather than acting on open. Production needs `MAIL_FROM` (a verified SendGrid sender), `APP_HOST` and a daily Heroku Scheduler job.
- **Dashboard card** "Top movers this week" (it was on the "discussed but skipped" list for the dashboard).
- Optional Skysoft monthly totals later would only add baseline history; the report's shape does not change.
