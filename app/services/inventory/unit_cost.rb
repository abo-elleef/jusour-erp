# frozen_string_literal: true

module Inventory
  # Cost of ONE main unit of an ingredient, in cents, kept to 10 decimals.
  #
  # Stock is kept in the smallest unit (a gram, a piece), so one unit can cost a
  # fraction of a cent: a gram of mayo is 8.83 piastres. Rounding that to whole
  # cents per unit would be a 2%+ error on every gram. So:
  #
  # - a per-unit cost is rounded with UnitCost.round (10 decimals), never .round
  #   or .to_i (6 decimals was not enough: 1 piastre per 30 kg drum is
  #   0.0000333 per gram);
  # - money is rounded to whole cents only for a line total (qty × unit cost).
  module UnitCost
    SCALE = 10

    module_function

    # A per-unit cost, from anything numeric (or nil → nil).
    def round(value)
      value.nil? ? nil : value.to_d.round(SCALE)
    end

    # Per-unit cost as a decimal, treating nil as zero.
    def of(value)
      value.to_d.round(SCALE)
    end

    # Forms show a per-unit cost in pounds to 6 decimals (9.166667): the full
    # 10 cannot be read in a field. A figure sent back unchanged keeps the stored
    # value, so re-saving a form never shaves a cost.
    FORM_DECIMALS = 6

    def for_form(cents)
      (cents.to_d / 100).round(FORM_DECIMALS)
    end

    def from_form(pounds, current_cents = nil)
      cents = round(BigDecimal(pounds.to_s.presence || "0") * 100)
      return current_cents.to_d if current_cents && for_form(current_cents) == for_form(cents)

      cents
    end

    # Whole cents for a quantity at a per-unit cost.
    def total(quantity, unit_cost)
      (quantity.to_d * unit_cost.to_d).round
    end
  end
end
