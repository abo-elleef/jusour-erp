# frozen_string_literal: true

# Demo sales for the Menu trends report: five months of completed orders for one
# demo company, shaped so every trend bucket shows up in both the weekly and the
# monthly view. Local databases only. Re-running replaces the previous demo
# orders (marked by their notes).
#
#   DATABASE_URL=postgres:///saqr_pos_development bin/rails runner script/seed_menu_trends_demo.rb
#   COMPANY="Chicken Demo" AS_OF=2026-11-28 ... (both optional)

abort "Refusing to run outside a local development database" unless ActiveRecord::Base.connection.current_database.include?("development")

MARK = "menu-trends-demo"
company = Company.find_by!(name: ENV.fetch("COMPANY", "Chicken Demo"))
Current.company = company
location = Location.branches.first || abort("No branch")
cashier = User.where(company: company).order(:created_at).first
as_of = Date.parse(ENV.fetch("AS_OF", Date.current.to_s))
first_day = as_of.beginning_of_week - 22.weeks
judged_week = (as_of.beginning_of_week - 1.week)..(as_of.beginning_of_week - 1)
october_on = Date.new(as_of.year, 10, 1)

# Units per average day. A profile can change the rate by date.
steady = {
  "أوريجينال" => 9, "سبايس كرافت" => 6, "أولد سكول" => 5, "كارمالايزد باربيكيو" => 4, "تشيز فرايز" => 5,
  "فرايز (صغير)" => 8, "فرايز (كبير)" => 6, "كولا (صغير)" => 10, "كولا (كبير)" => 7, "مياه" => 6,
  "ثومية" => 9, "كولسلو" => 4, "سناك بوكس 2 قطع" => 7, "دينر بوكس 3 قطع" => 6, "وجبة صولو 3 قطع" => 4,
  "توين تندر 5 قطع" => 3, "هابي ميل تشيكن" => 3, "هابي ميل استربس" => 2, "فاميلي ميل 9 قطع" => 2,
  "وجبة العيلة 12 قطعة" => 1.6, "أرز مبهر سادة" => 3, "صوص جبنة" => 3, "صوص رانش" => 2.5, "2 عيش" => 4,
  "عصير" => 2, "لتر كولا" => 2, "تشيكن راب" => 3, "رانشي مانشي" => 2.5, "ميكس بوكس 4 قطع" => 2
}.transform_values { |rate| ->(_day) { rate } }

low_volume = {
  "موتزريلا" => 0.6, "صوص تكساس" => 0.8, "تبديل قطعة" => 0.4, "وجبة ريزو جريل" => 0.5,
  "سوبر فاميلي ميل 18 قطعة" => 0.3, "قطعة استربس" => 0.7, "صوص باربيكيو" => 1
}.transform_values { |rate| ->(_day) { rate } }

in_judged = ->(day) { judged_week.cover?(day) }
shaped = {
  # Weekly view: the judged week against the four before it.
  "فاير فرايز" => ->(day) { in_judged.(day) || day > judged_week.last ? 6.6 : 3 },        # rising
  "تشيز لافرز" => ->(day) { in_judged.(day) || day > judged_week.last ? 5 : 2.5 },         # rising (promo)
  "حلقات بصل" => ->(day) { in_judged.(day) || day > judged_week.last ? 4 : 0.8 },          # rising from low volume
  "فولكانو" => ->(day) { in_judged.(day) ? 1.7 : 5 },                                        # declining
  "وجبة ريزو" => ->(day) { in_judged.(day) ? 2 : 4 },                                        # declining
  "مشروم مارفلز" => ->(day) { day >= judged_week.first ? 0 : 3 },                           # stopped
  "ديسكفري" => ->(day) { day >= judged_week.first ? 3 : 0 },                                # new
  # Monthly view: October against July to September.
  "كرانشي فرايز" => ->(day) { day >= october_on ? 4.5 : 2.5 },                              # rising
  "سوبر دينر بوكس 4 قطع" => ->(day) { day >= october_on ? 1.5 : 3 },                       # declining
  "فاليو ميل 6 قطع" => ->(day) { day >= october_on ? 1.5 : 0 },                             # new
  "فرايتي ميل 12 قطعة" => ->(day) { day >= october_on ? 0 : 2 }                             # stopped
}
# Left unsold on purpose (the "Not selling" bucket): every other available item.

profiles = steady.merge(low_volume).merge(shaped)
items = MenuItem.where(name: profiles.keys).index_by(&:name)
missing = profiles.keys - items.keys
abort "Missing menu items: #{missing.join(', ')}" if missing.any?

# Thursday and Friday are the busy days; two days closed to show per-day rates.
day_factor = { 6 => 1.0, 0 => 0.8, 1 => 0.8, 2 => 0.85, 3 => 0.9, 4 => 1.25, 5 => 1.4 }
closed = [Date.new(as_of.year, 10, 16), Date.new(as_of.year, 11, 6)]
rng = Random.new(42)

old = Order.where(company: company, notes: MARK)
OrderItem.where(order_id: old.select(:id)).delete_all
removed = old.delete_all

orders_count = 0
lines_count = 0
(first_day..as_of).each do |day|
  next if closed.include?(day)

  factor = day_factor.fetch(day.wday) * (day == as_of ? 0.5 : 1.0)
  units = profiles.flat_map do |name, rate|
    expected = rate.call(day) * factor * rng.rand(0.85..1.15)
    count = expected.floor + (rng.rand < expected % 1 ? 1 : 0)
    [items[name]] * count
  end
  next if units.empty?

  units.shuffle!(random: rng)
  baskets = []
  baskets << units.shift(rng.rand(1..5)) until units.empty?

  now = Time.current
  order_rows = baskets.map do |basket|
    subtotal = basket.sum(&:base_price_cents)
    at = day.in_time_zone.change(hour: rng.rand(12..23), min: rng.rand(0..59))
    { company_id: company.id, location_id: location.id, user_id: cashier.id, status: "completed",
      order_type: %w[pickup delivery table].sample(random: rng), business_date: day, notes: MARK,
      subtotal_cents: subtotal, tax_cents: 0, total_cents: subtotal, placed_at: at, created_at: at, updated_at: now }
  end
  ids = Order.insert_all!(order_rows, returning: :id).rows.flatten

  line_rows = baskets.zip(ids).flat_map do |basket, order_id|
    basket.tally.map do |item, quantity|
      { order_id: order_id, menu_item_id: item.id, quantity: quantity, unit_price_cents: item.base_price_cents,
        created_at: now, updated_at: now }
    end
  end
  OrderItem.insert_all!(line_rows)
  orders_count += ids.size
  lines_count += line_rows.size
end

puts "#{company.name}: removed #{removed} old demo orders, added #{orders_count} orders / #{lines_count} lines " \
     "from #{first_day} to #{as_of} at #{location.name}"
