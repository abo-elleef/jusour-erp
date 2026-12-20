# frozen_string_literal: true

module Inventory
  # Changes one recipe line of a menu item — a line of the item recipe or of a
  # saved recipe per choice — and the same line wherever else the item has it:
  # the same ingredient in the same quantity and unit, in the item recipe or
  # any saved recipe per choice. A line that already differs (3 strips in one
  # version, 2 in another) is left alone. All or nothing.
  class SharedRecipeLineUpdate
    Result = Data.define(:ok, :count, :errors) do
      def ok? = ok
    end

    # line: a Recipe or a CombinationRecipeLine of menu_item.
    # quantity / unit: as typed; unit blank means the ingredient's base unit.
    def self.call(menu_item:, line:, quantity:, unit:)
      new(menu_item, line).call(quantity, unit)
    end

    def initialize(menu_item, line)
      @menu_item = menu_item
      @line = line
    end

    def call(quantity, unit)
      lines = [@line] + matching_lines
      errors = []
      ActiveRecord::Base.transaction do
        lines.each do |line|
          next if assign(line, quantity, unit).save

          errors = line.errors.full_messages
          raise ActiveRecord::Rollback
        end
      end
      Result.new(ok: errors.empty?, count: errors.empty? ? lines.size : 0, errors: errors)
    end

    private

    def matching_lines
      ingredient_id = @line.ingredient_id
      before = signature(@line)
      item_lines = @menu_item.recipes.where(ingredient_id: ingredient_id).includes(:unit_ref, :ingredient).to_a
      version_lines = CombinationRecipeLine.joins(:combination_recipe)
        .where(combination_recipes: { menu_item_id: @menu_item.id }, ingredient_id: ingredient_id)
        .includes(:unit_ref, :ingredient).to_a
      (item_lines + version_lines).reject { |line| same_record?(line) }.select { |line| signature(line) == before }
    end

    def same_record?(line) = line.instance_of?(@line.class) && line.id == @line.id

    def signature(line)
      [quantity_of(line).to_d, line.unit.presence || line.ingredient.unit]
    end

    def quantity_of(line) = line.is_a?(Recipe) ? line.quantity_used : line.quantity

    def assign(line, quantity, unit)
      line.is_a?(Recipe) ? line.assign_attributes(quantity_used: quantity, unit: unit) : line.assign_attributes(quantity: quantity, unit: unit)
      line
    end
  end
end
