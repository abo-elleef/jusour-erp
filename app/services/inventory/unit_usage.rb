# frozen_string_literal: true

module Inventory
  # Everywhere one unit of measure is used, for its page.
  #
  # A line that names no unit is measured in its ingredient's main unit, so it
  # counts as using that unit. The exception is stock adjustments: most are
  # written by the system with no unit, so only those typed in a unit count.
  class UnitUsage
    # Every column that points at a unit — what blocks deleting one.
    REFERENCES = {
      "Ingredient" => %i[unit_id count_unit_id],
      "IngredientUnit" => %i[unit_id],
      "Recipe" => %i[unit_id],
      "ModifierRecipe" => %i[unit_id],
      "CombinationRecipeLine" => %i[unit_id],
      "ManufacturingTemplate" => %i[yield_unit_id],
      "ManufacturingTemplateLine" => %i[unit_id],
      "ManufacturingRun" => %i[main_input_unit_id],
      "StockTransferLine" => %i[unit_id],
      "StockTransferTemplateLine" => %i[unit_id],
      "StockTakeItem" => %i[counted_unit_id],
      "StockAdjustment" => %i[unit_id],
      "VendorInvoiceLine" => %i[unit_id],
      "VendorCreditNoteLine" => %i[unit_id],
      "CustomerInvoiceLine" => %i[unit_id],
      "CreditNoteLine" => %i[unit_id]
    }.freeze

    # key => [line model, parent association]
    DOCUMENTS = {
      vendor_invoices: ["VendorInvoiceLine", :vendor_invoice],
      vendor_credit_notes: ["VendorCreditNoteLine", :vendor_credit_note],
      customer_invoices: ["CustomerInvoiceLine", :customer_invoice],
      credit_notes: ["CreditNoteLine", :credit_note],
      stock_transfers: ["StockTransferLine", :stock_transfer],
      stock_transfer_templates: ["StockTransferTemplateLine", :stock_transfer_template],
      stock_takes: ["StockTakeItem", :stock_take]
    }.freeze

    Document = Struct.new(:key, :count, :last_used_at)

    def self.referenced?(unit)
      REFERENCES.any? do |model, columns|
        columns.any? { |column| model.constantize.unscoped.where(column => unit.id).exists? }
      end
    end

    def initialize(unit)
      @unit = unit
    end

    def ingredients
      alternates = ::IngredientUnit.where(unit_id: @unit.id).select(:ingredient_id)
      ::Ingredient.where(unit_id: @unit.id)
        .or(::Ingredient.where(count_unit_id: @unit.id))
        .or(::Ingredient.where(id: alternates))
        .includes(:unit_ref, ingredient_units: :unit_ref)
        .order(:name, :id)
    end

    def recipes
      measured_in_unit(::Recipe).joins(:menu_item)
        .includes(:menu_item, :unit_ref, ingredient: :unit_ref)
        .order("menu_items.name", "ingredients.name", "recipes.id")
    end

    def modifiers
      measured_in_unit(::ModifierRecipe).joins(modifier: :modifier_group)
        .includes(:unit_ref, ingredient: :unit_ref, modifier: :modifier_group)
        .order("modifier_groups.name", "modifiers.name", "ingredients.name", "modifier_recipes.id")
    end

    def combinations
      measured_in_unit(::CombinationRecipeLine).joins(combination_recipe: :menu_item)
        .includes(:unit_ref, ingredient: :unit_ref, combination_recipe: :menu_item)
        .order("menu_items.name", "combination_recipes.id", "ingredients.name", "combination_recipe_lines.id")
    end

    # Templates that make something in this unit, or take an input in it.
    def templates
      inputs = measured_in_unit(::ManufacturingTemplateLine).select(:manufacturing_template_id)
      outputs = ::ManufacturingTemplate.joins(:output_ingredient)
        .where("COALESCE(manufacturing_templates.yield_unit_id, ingredients.unit_id) = ?", @unit.id).select(:id)
      ::ManufacturingTemplate.where(id: inputs).or(::ManufacturingTemplate.where(id: outputs))
        .includes(:yield_unit_ref, output_ingredient: :unit_ref,
                  manufacturing_template_lines: [:unit_ref, { ingredient: :unit_ref }])
        .order(:name, :id)
    end

    def measures?(unit_id, ingredient)
      (unit_id || ingredient.unit_id) == @unit.id
    end

    # How many documents of each asked-for kind have a line in this unit, and
    # when the newest was made. Kinds with none are left out.
    def documents(keys)
      found = DOCUMENTS.slice(*keys).map do |key, (model, parent)|
        lines = measured_in_unit(model.constantize, count_column(model)).joins(parent)
        # An item nobody counted says nothing about the unit.
        lines = lines.where.not(counted_quantity: nil) if key == :stock_takes
        table = model.constantize.reflect_on_association(parent).klass.table_name
        Document.new(key, *lines.pick(Arel.sql("COUNT(DISTINCT #{table}.id)"), Arel.sql("MAX(#{table}.created_at)")))
      end
      if keys.include?(:stock_adjustments)
        typed = ::StockAdjustment.joins(:ingredient).where(unit_id: @unit.id)
        found << Document.new(:stock_adjustments, typed.count, typed.maximum(:created_at))
      end
      found.select { |document| document.count.positive? }
    end

    private

    def count_column(model)
      model == "StockTakeItem" ? :counted_unit_id : :unit_id
    end

    def measured_in_unit(model, column = :unit_id)
      model.joins(:ingredient).where("COALESCE(#{model.table_name}.#{column}, ingredients.unit_id) = ?", @unit.id)
    end
  end
end
