# frozen_string_literal: true

module Inventory
  # A purchase unit's rate was corrected (1 kilo = 80 bags, not 15), so the cost
  # per bag worked out at the old rate is wrong: 125 a kilo is 1.56 a bag, not
  # 8.33. Nothing recalculates it, because the cost only moves with a receipt.
  #
  # .offer says what the last invoice gives at the rate as it stands now, and
  # .apply! takes it. Never applied on its own: the rate may have been changed
  # because the pack itself changed, and then the old stock's cost was right.
  #
  # Only a rate the last invoice was bought in counts: no other rate is part of
  # the cost. Offered until someone decides a cost (an edit of it in the history
  # after the rate change), for RECENT at most: after that a difference is prices
  # moving, not the rate.
  class RateChangeCost
    RECENT = 60.days
    # Below this the difference is ordinary averaging between invoices.
    TOLERANCE = BigDecimal("0.10")
    # A batch this close to the old cost, or to the last invoice at the old
    # rate, was priced at it.
    SAME_PRICE = BigDecimal("0.01")

    # The switch to the running average saves its cost changes in the history
    # just before it stamps the company. Nobody decided those one by one.
    SWITCH_WINDOW = 5.minutes

    Offer = Data.define(:old_rate_cents, :from_cents, :to_cents, :unit, :changed_on, :invoice)

    def self.offer(ingredient) = new(ingredient).offer

    # [[ingredient, Offer], ...] for every active ingredient of the company with
    # one, furthest off first. Only those with a recent rate change are looked
    # at, so it stays a handful of queries each for a few ingredients.
    def self.pending
      changed = Audited::Audit.where(auditable_type: "Ingredient", action: "unit_rate_changed", created_at: RECENT.ago..)
      Ingredient.active.where(id: changed.select(:auditable_id)).includes(:unit_ref, ingredient_units: :unit_ref)
        .filter_map { |ingredient| (found = offer(ingredient)) && [ingredient, found] }
        .sort_by { |ingredient, found| [-[found.from_cents / found.to_cents, found.to_cents / found.from_cents].max, ingredient.name] }
    end

    def self.apply!(ingredient) = new(ingredient).apply!

    def initialize(ingredient)
      @ingredient = ingredient
    end

    # => Offer, or nil when there is nothing to correct.
    def offer
      last = IngredientLastInvoiceCost.new(@ingredient).call if rate_changes.any?
      return if last.nil?

      bought_in = units_on(last.invoice)
      changes = rate_changes.select { |c| bought_in.include?(c.audited_changes["unit"]) }
      return if changes.empty? || cost_decided_since?(changes.last)

      from = UnitCost.of(@ingredient.cost_per_unit_cents)
      to = UnitCost.of(last.unit_cost_cents)
      return unless from.positive? && (from - to).abs > to * TOLERANCE

      unit = changes.last.audited_changes["unit"]
      Offer.new(from_cents: from, to_cents: to, unit: unit, changed_on: changes.last.created_at.to_date,
                invoice: last.invoice, old_rate_cents: at_old_rate(to, changes, unit))
    end

    # Moves the cost, the running average and the stock priced at the old cost
    # to the offered one. Returns the Offer applied, or nil when there is none.
    def apply!
      Ingredient.transaction do
        @ingredient.lock!
        accepted = offer
        next if accepted.nil?

        reprice_batches(accepted)
        # Not audited, like every move of the average; the cost below is.
        @ingredient.update_columns(average_cost_cents: accepted.to_cents, average_cost_at: Time.current) if @ingredient.average_cost_cents
        @ingredient.cost_per_unit_cents = accepted.to_cents
        # A cost correction must not fail on an unrelated problem elsewhere on
        # the ingredient (as RunningAverageSwitch).
        @ingredient.save!(validate: false)
        accepted
      end
    end

    private

    # Oldest first. Several units are often corrected in one save.
    def rate_changes
      @rate_changes ||= @ingredient.audits.where(action: "unit_rate_changed", created_at: RECENT.ago..)
        .reorder(:created_at, :version).to_a
    end

    # The last word on the cost since the rate change was a person's. When it
    # was the switch's, it may have undone a correction made by hand.
    def cost_decided_since?(change)
      last_edit = @ingredient.audits.where(action: "update", created_at: change.created_at..)
        .where("audited_changes ? 'cost_per_unit_cents'").maximum(:created_at)
      return false if last_edit.nil?

      switched_at = CompanySetting.current_or_initialize.ingredient_cost_from_average_at
      switched_at.nil? || !last_edit.between?(switched_at - SWITCH_WINDOW, switched_at)
    end

    # What the same invoice gave before the first of these corrections.
    def at_old_rate(cents, changes, unit)
      old_rate = changes.find { |c| c.audited_changes["unit"] == unit }.audited_changes["base_units_per_unit"].first.to_d
      old_rate.positive? ? UnitCost.round(cents * @ingredient.base_units_per(unit).to_d / old_rate) : cents
    end

    def units_on(invoice)
      VendorInvoiceLine.where(vendor_invoice_id: invoice.id, ingredient_id: @ingredient.id)
        .joins(:unit_ref).distinct.pluck("units.name")
    end

    def reprice_batches(accepted)
      StockBatch.with_stock.where(ingredient_id: @ingredient.id).find_each do |batch|
        price = batch.cost_per_unit_cents.to_d
        next if [accepted.from_cents, accepted.old_rate_cents].none? { |old| (price - old).abs <= old * SAME_PRICE }

        batch.update!(cost_per_unit_cents: accepted.to_cents)
      end
    end
  end
end
