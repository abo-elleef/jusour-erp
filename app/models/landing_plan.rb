# frozen_string_literal: true

# The packages on the public pricing pages, in whole EGP. The only place their
# figures are written: the words are in landing_pricing of the locale. Limits
# are not enforced by the app; Company#plan_name is a label.
class LandingPlan < Data.define(:key, :monthly, :warehouses, :users)
  # A year is paid as ten months.
  MONTHS_PER_YEAR_PAID = 10

  # Distribution is priced per company, restaurants per branch. users: nil = no limit.
  ALL = {
    "distribution" => [
      new(key: "start", monthly: 1_500, warehouses: 1, users: 5),
      new(key: "growth", monthly: 2_900, warehouses: 3, users: 15),
      new(key: "complete", monthly: 4_900, warehouses: 6, users: nil)
    ],
    "restaurants" => [
      new(key: "cashier", monthly: 900, warehouses: nil, users: nil),
      new(key: "restaurant", monthly: 1_700, warehouses: nil, users: nil),
      new(key: "chain", monthly: 2_500, warehouses: nil, users: nil)
    ]
  }.freeze
  RECOMMENDED = %w[growth restaurant].freeze

  # One-time setup and training, free with a yearly payment. Per branch for restaurants.
  SETUP = { "distribution" => 6_000, "restaurants" => 3_000 }.freeze
  EXTRA_WAREHOUSE = 400
  EXTRA_BRANCH_DISCOUNT_PERCENT = 20

  def self.for(business) = ALL.fetch(business)

  def self.find(business, key) = ALL.fetch(business, []).find { |plan| plan.key == key }

  def self.from_price(business) = self.for(business).map(&:monthly).min

  def yearly = monthly * MONTHS_PER_YEAR_PAID

  def recommended? = RECOMMENDED.include?(key)

  # A month for this many branches: the first at full price, the rest discounted.
  def monthly_for_branches(count)
    monthly + ((count - 1) * monthly * (100 - EXTRA_BRANCH_DISCOUNT_PERCENT) / 100)
  end
end
