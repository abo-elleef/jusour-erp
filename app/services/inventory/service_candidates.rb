# frozen_string_literal: true

module Inventory
  # Stock items that look like services billed by a vendor (delivery,
  # transport, a tax line, design work) rather than goods: bought on vendor
  # invoices, only ever one or two at a time, and never drawn down by anything
  # — no recipe, manufacturing, sale, transfer out. A list for a person to
  # confirm item by item, not a rule: nothing here changes an item.
  class ServiceCandidates
    MAX_LINE_QUANTITY = 2
    DRAWDOWN_TYPES = %w[consumption production_consumption customer_sale transfer_out].freeze

    Row = Struct.new(:ingredient, :invoice_lines, :billed_cents, :count_corrections, keyword_init: true)

    def call
      ids = candidate_ids
      return [] if ids.empty?

      lines = VendorInvoiceLine.joins(:vendor_invoice)
        .where(ingredient_id: ids, vendor_invoices: { draft: false })
        .group(:ingredient_id)
        .pluck(:ingredient_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(vendor_invoice_lines.line_total_cents)"))
        .to_h { |id, count, total| [id, [count, total]] }
      corrections = StockAdjustment.where(ingredient_id: ids, adjustment_type: "cycle_count_correction")
        .group(:ingredient_id).count

      Ingredient.where(id: ids).includes(:ingredient_category).order(:name).map do |ingredient|
        count, total = lines.fetch(ingredient.id, [0, 0])
        Row.new(ingredient: ingredient, invoice_lines: count, billed_cents: total.to_i,
                count_corrections: corrections.fetch(ingredient.id, 0))
      end
    end

    private

    def candidate_ids
      bought = VendorInvoiceLine.joins(:vendor_invoice).where(vendor_invoices: { draft: false })
      Ingredient.stocked
        .where(id: bought.select(:ingredient_id))
        .where.not(id: bought.where("vendor_invoice_lines.quantity > ?", MAX_LINE_QUANTITY).select(:ingredient_id))
        .where.not(id: Recipe.select(:ingredient_id))
        .where.not(id: ModifierRecipe.select(:ingredient_id))
        .where.not(id: CombinationRecipeLine.select(:ingredient_id))
        .where.not(id: ManufacturingTemplateLine.select(:ingredient_id))
        .where.not(id: ManufacturingTemplate.select(:output_ingredient_id))
        .where.not(id: CustomerInvoiceLine.select(:ingredient_id))
        .where.not(id: StockAdjustment.where(adjustment_type: DRAWDOWN_TYPES).select(:ingredient_id))
        .pluck(:id)
    end
  end
end
