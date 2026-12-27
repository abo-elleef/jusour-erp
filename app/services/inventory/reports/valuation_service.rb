# frozen_string_literal: true

module Inventory
  module Reports
    # Rows of the valuation report: a quantity of an ingredient and its value at
    # the ingredient's cost per unit.
    #
    # Company-wide there is one row per ingredient, on its total on-hand. Split
    # by branch, or narrowed to one, a row is what one location holds.
    #
    # A balance below zero is valued at zero (Ingredient#value_cents_of), and that
    # happens per row. So 10 kg in one branch and -4 kg in another is worth 10 kg
    # across the branches but 6 kg company-wide: the branch values add up to more
    # than the company total. branch_difference_cents is that gap, for the report
    # to state rather than show two totals that disagree.
    class ValuationService
      Row = Struct.new(:ingredient, :location, :quantity, keyword_init: true) do
        def value_cents
          ingredient.value_cents_of(quantity)
        end

        def negative?
          quantity.negative?
        end
      end

      def initialize(ingredients, location: nil)
        @ingredients = ingredients.to_a
        @location = location
      end

      # What the category and vendor groupings list.
      def rows
        @rows ||= @location ? branch_rows : company_rows
      end

      # { Location => rows }, in the configured location order. The nil key, last,
      # is on-hand that no location accounts for.
      def by_branch
        @by_branch ||= begin
          groups = branch_rows.group_by(&:location)
          unplaced = @location ? [] : unplaced_rows
          ordered = groups.sort_by { |location, _| [location.position.to_i, location.name.to_s] }.to_h
          unplaced.any? ? ordered.merge(nil => unplaced) : ordered
        end
      end

      def total_cents
        rows.sum(&:value_cents)
      end

      def branch_difference_cents
        total_cents - by_branch.values.flatten.sum(&:value_cents)
      end

      private

      def company_rows
        @ingredients.map { |i| Row.new(ingredient: i, quantity: i.quantity_on_hand.to_d) }
      end

      # Items a location holds none of are left out: most items are stocked in
      # only some of them, and those lines would only repeat zeros.
      def branch_rows
        @branch_rows ||= @ingredients.flat_map do |ingredient|
          balances_for(ingredient).filter_map do |balance|
            next if balance.quantity_on_hand.zero?
            next if @location && balance.location_id != @location.id

            Row.new(ingredient: ingredient, location: balance.location, quantity: balance.quantity_on_hand.to_d)
          end
        end
      end

      def unplaced_rows
        @ingredients.filter_map do |ingredient|
          quantity = ingredient.quantity_on_hand.to_d - balances_for(ingredient).sum { |b| b.quantity_on_hand.to_d }
          Row.new(ingredient: ingredient, quantity: quantity) unless quantity.zero?
        end
      end

      def balances_for(ingredient)
        @balances ||= IngredientLocation.where(ingredient_id: @ingredients.map(&:id))
          .includes(:location).group_by(&:ingredient_id)
        @balances.fetch(ingredient.id, [])
      end
    end
  end
end
