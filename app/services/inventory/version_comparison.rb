# frozen_string_literal: true

module Inventory
  # Every version of a menu item side by side (Single / Large x Not spicy /
  # Spicy): the full recipe and cost of each, the standard version first, and
  # the ingredients split into those every version uses equally and those that
  # differ. Quantities come from LineConsumption, so they are exactly what
  # stock deduction takes.
  #
  # A version is one choice from each version group: the groups that give each
  # choice its own recipe (the matrix), then the other groups where one choice
  # must be made and it changes the recipe, while the versions still fit side
  # by side. A split group (12 pieces: 4 hot + 8 cold) counts with all its
  # pieces on one choice — all hot, all cold; a mix costs between the two.
  # Multi-choice and optional groups are add-ons, not versions.
  class VersionComparison
    # More versions than this do not fit side by side; they are listed instead.
    MAX_COLUMNS = 6

    # What one piece of a split choice costs to make, and adds to the price.
    Piece = Data.define(:modifier, :count, :cost_cents, :price_cents)

    # modifiers: a split choice appears once per piece, as on a sold line.
    Version = Data.define(:modifiers, :label, :pieces, :quantities, :costs, :cost_cents, :extra_cents) do
      def key = CombinationRecipe.key_for(modifiers.map(&:id))
    end

    # matrix: an Inventory::RecipeMatrix, whose loaded item is reused.
    def initialize(matrix)
      @menu_item = matrix.menu_item
      @matrix = matrix
    end

    # Worth showing: two versions or more, few enough to read, with a recipe.
    def any?
      attachments.any? && version_count.between?(2, RecipeMatrix::MANY_ROWS) && versions.any? { |v| v.quantities.any? }
    end

    def side_by_side? = version_count <= MAX_COLUMNS

    # The item's group attachments that make up a version, in the item's order.
    def attachments
      @attachments ||= begin
        fixed, others = @matrix.attachments.partition(&:recipe_matrix)
        fixed = fixed.select { |a| choices(a).any? }
        size = fixed.map { |a| choices(a).size }.reduce(1, :*)
        others = others.select { |a| version_group?(a) }.select do |a|
          fits = size * choices(a).size <= MAX_COLUMNS
          size *= choices(a).size if fits
          fits
        end
        @matrix.attachments.select { |a| fixed.include?(a) || others.include?(a) }
      end
    end

    # Standard first, the rest in the order of the item's choices.
    def versions
      @versions ||= begin
        first, *rest = attachments.map { |a| choices(a) }
        all = first ? first.product(*rest) : []
        ([standard_choices] + all).uniq.first(all.size).map { |chosen| version_for(chosen) }
      end
    end

    def standard = versions.first

    # Ingredients every version uses in the same quantity, dearest first.
    def shared
      @shared ||= ingredients.reject { |i| differs?(i) }.sort_by { |i| [-standard.costs[i], i.name] }
    end

    def shared_cost_cents = shared.sum { |i| standard.costs[i] }

    # The others, dearest first: each at the most it costs in any version.
    def differing
      @differing ||= ingredients.select { |i| differs?(i) }
        .sort_by { |i| [-versions.map { |v| v.costs.fetch(i, 0) }.max, i.name] }
    end

    # [[ingredient, quantity more (+) or less (-) than standard], ...], less
    # first, each side in the order of the differing ingredients.
    def changes_from_standard(version)
      differing.map { |i| [i, version.quantities.fetch(i, 0) - standard.quantities.fetch(i, 0)] }
        .reject { |_i, delta| delta.round(6).zero? }
        .partition { |_i, delta| delta.negative? }.flatten(1)
    end

    private

    def version_count = attachments.map { |a| choices(a).size }.reduce(1, :*)

    def version_group?(attachment)
      group = attachment.modifier_group
      group.required && !group.multi_select &&
        choices(attachment).any? { |modifier| modifier.modifier_recipes.any? }
    end

    # What can be sold: the active options, and none (nil) where optional.
    def choices(attachment)
      group = attachment.modifier_group
      active = group.available_modifiers
      active.empty? || group.required ? active : [nil, *active]
    end

    # The saved choice of each group, else its first.
    def standard_choices
      attachments.map do |a|
        choices(a).compact.find { |modifier| modifier.id == a.standard_modifier_id } || choices(a).first
      end
    end

    def version_for(chosen)
      counted = attachments.zip(chosen).select(&:last)
      modifiers = counted.flat_map { |a, modifier| [modifier] * piece_count(a) }
      lines = LineConsumption.call(menu_item: @menu_item, modifiers: modifiers).group_by(&:ingredient)
      quantities = lines.transform_values { |group| group.sum(&:base_quantity) }.reject { |_i, quantity| quantity.round(6).zero? }
      label = attachments.zip(chosen).map do |a, modifier|
        next I18n.t("menu.recipe_matrix.no_choice", group: a.modifier_group.name) unless modifier

        piece_count(a) > 1 ? "#{modifier.name} ×#{piece_count(a)}" : modifier.name
      end
      pieces = counted.filter_map { |a, modifier| piece_for(modifier, piece_count(a)) if piece_count(a) > 1 }
      Version.new(modifiers: modifiers, label: label, pieces: pieces, quantities: quantities,
        costs: lines.transform_values { |group| group.sum(&:cost_cents) },
        cost_cents: lines.values.flatten.sum(&:cost_cents),
        extra_cents: modifiers.sum(&:price_adjustment_cents))
    end

    def piece_count(attachment) = attachment.split? ? attachment.split_count.to_i : 1

    def piece_for(modifier, count)
      cost = modifier.modifier_recipes.sum { |r| (r.base_quantity * r.ingredient.cost_per_unit_cents).round }
      Piece.new(modifier: modifier, count: count, cost_cents: cost, price_cents: modifier.price_adjustment_cents)
    end

    def ingredients = @ingredients ||= versions.flat_map { |v| v.quantities.keys }.uniq

    def differs?(ingredient)
      versions.map { |v| v.quantities.fetch(ingredient, 0).to_d.round(6) }.uniq.size > 1
    end
  end
end
