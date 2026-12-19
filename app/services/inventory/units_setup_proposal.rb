# frozen_string_literal: true

module Inventory
  # For the units setup page: which ingredients break the "smallest unit is the
  # main unit" rule, and what to move each one to. Nothing here saves anything;
  # RebaseIngredient#preview checks every suggestion.
  #
  # The target is the smallest thing the ingredient is really used in:
  #   - a weight or volume anywhere in its unit names → the gram / ml, with N
  #     read from the main unit's name ("جالون ٣ كيلو" → 3000), or from a
  #     measured unit's rate when the main unit is a bare container;
  #   - a count in the main unit's name ("كيس عيش * ١٢", "(٢٠ قطعة)") → the
  #     piece, N = that count;
  #   - otherwise its smallest existing unit, N = 1 ÷ that unit's rate (and
  #     on to the piece when that unit is itself a pack: "عمود * 50");
  #   - nothing to go by ("كرتونة" with no other unit): listed with the unit and
  #     N left blank for the owner to fill in.
  #
  # A rate typed by hand that disagrees with the unit names is reported
  # (rate_says) so the owner sees both and picks; the names win by default.
  #
  # need:
  #   :needed    a unit is smaller than the main unit, or the main unit is a pack
  #   :optional  the main unit is a plain kg / litre: exact to the gram already,
  #              moving to the gram is a choice; or nothing says whether a
  #              smaller unit exists, so the main unit may already be right
  class UnitsSetupProposal
    Proposal = Struct.new(:ingredient, :new_unit, :per_old_unit, :basis, :need, :rate_says, :preview,
      keyword_init: true) do
      def id = ingredient.id
      def ready? = new_unit.present? && per_old_unit.present? && preview&.ok?
      def needed? = need == :needed
      def rate_mismatch? = rate_says.present? && per_old_unit.present? && rate_says != per_old_unit
    end

    SMALLEST = { mass: "g", volume: "ml" }.freeze
    PIECE = "pieces"
    # How close a hand-typed rate must be to the name's reading to count as the same.
    AGREE = BigDecimal("0.005")

    def self.call(...) = new(...).call

    def initialize(ingredients:, company: Current.company)
      @ingredients = ingredients
      @company = company
      @review = UnitConversionReview.new([])
    end

    # How many need converting, without the (slower) previews — for a banner.
    def needed_count
      @skip_unit_lookup = true
      @ingredients.count { |ingredient| suggest(ingredient)&.dig(:need) == :needed }
    ensure
      @skip_unit_lookup = false
    end

    # Previews use the ingredients as loaded (preload ingredient_units:
    # :unit_ref) and every recipe line read up front, one query per table, so
    # the page's query count does not grow with its rows.
    def call
      suggestions = @ingredients.filter_map do |ingredient|
        suggestion = suggest(ingredient)
        [ingredient, suggestion] if suggestion
      end
      previewed = suggestions.select { |_ingredient, s| s[:unit] && s[:n] }.map { |ingredient, _s| ingredient.id }
      lines = RebaseIngredient.recipe_lines_by_ingredient(previewed)

      suggestions.map do |ingredient, suggestion|
        preview = if suggestion[:unit] && suggestion[:n]
                    RebaseIngredient.new(ingredient: ingredient, new_unit: suggestion[:unit],
                      per_old_unit: suggestion[:n]).preview(lines: lines.fetch(ingredient.id, []))
                  end
        Proposal.new(ingredient: ingredient, new_unit: suggestion[:unit], per_old_unit: suggestion[:n],
          basis: suggestion[:basis], need: suggestion[:need], rate_says: suggestion[:rate_says], preview: preview)
      end
    end

    # { unit:, n:, basis:, need:, rate_says: } for an ingredient that should
    # move; nil when it already follows the rule.
    def suggest(ingredient)
      main = ingredient.unit.to_s
      alts = ingredient.ingredient_units.to_a
      smaller = alts.select { |iu| iu.base_units_per_unit.to_d < 1 }
      main_size = @review.physical_size_of(main)
      main_count = piece_count(main)
      measured_alt = alts.find { |iu| @review.physical_size_of(iu.unit.to_s) }

      return nil if smallest_unit?(main) && smaller.empty?

      need = smaller.any? || main_count || (main_size && !main_size[:exact]) ? :needed : :optional
      rate_n = smaller.any? ? nice(1 / smaller.min_by { |iu| iu.base_units_per_unit.to_d }.base_units_per_unit.to_d) : nil

      # A size written into the main unit's name ("جالون ٣ كيلو") beats a typed
      # rate; a bare container word ("جالون") does not — a jug sold as a
      # "gallon" is rarely 3,785 ml, so a weighed unit's rate wins over it.
      alt_size = measured_alt && @review.physical_size_of(measured_alt.unit.to_s)
      bare_container = main_size && main_size[:exact] && container_word?(main)
      size, amount =
        if main_size && !bare_container then [main_size, main_size[:amount]]
        elsif alt_size then [alt_size, alt_size[:amount] / measured_alt.base_units_per_unit.to_d]
        end
      # A bare "gallon" with nothing weighed beside it: the size is unknown, so
      # the owner types it in rather than the page guessing 3,785 ml.
      return result(nil, nil, :unknown_size, :needed, nil) if bare_container && size.nil?

      if size
        n = nice(amount)
        target = unit_named(SMALLEST.fetch(size[:dimension]))
        return result(target, n, :measure, need, rate_check(ingredient, smaller, target, n))
      end

      if main_count
        return result(unit_named(PIECE), main_count, :pack, need, rate_check(ingredient, smaller, unit_named(PIECE), main_count))
      end

      if smaller.empty?
        return nil if ingredient.service? || main.blank?

        return result(nil, nil, :unknown_size, :optional, nil)
      end

      row = smaller.min_by { |iu| iu.base_units_per_unit.to_d }
      if (inner = piece_count(row.unit.to_s))
        return result(unit_named(PIECE), nice(rate_n * inner), :pack, need, nil)
      end

      result(row.unit_ref, rate_n, :smaller_unit, need, nil)
    end

    private

    def result(unit, n, basis, need, rate_says)
      { unit: unit, n: n, basis: basis, need: need, rate_says: rate_says }
    end

    # The N a hand-typed smaller unit implies for the target, when it disagrees
    # with the names; nil when they agree or there is nothing to compare.
    def rate_check(_ingredient, smaller, target, n)
      return nil if smaller.empty?

      row = smaller.min_by { |iu| iu.base_units_per_unit.to_d }
      implied = if row.unit_id == target.id then 1 / row.base_units_per_unit.to_d
                elsif (size = @review.physical_size_of(row.unit.to_s)) && size[:dimension]
                  size[:amount] / row.base_units_per_unit.to_d
                end
      return nil if implied.nil?

      implied = nice(implied)
      ((implied - n).abs / n) <= AGREE ? nil : implied
    end

    # The count a unit is named after: "* 12", or "(٢٠ قطعة)" / "14 قطعة".
    def piece_count(name)
      count = @review.pack_count_of(name)
      return count if count && count > 1

      normalized = name.to_s.tr("٠١٢٣٤٥٦٧٨٩", "0123456789")
      labels = [PIECE, I18n.t("inventory.unit_labels.#{PIECE}", locale: :ar), "قطع", "pcs"].uniq
      labels.each do |label|
        match = normalized.match(/(\d+(?:[.,]\d+)?)\s*#{Regexp.escape(label)}/)
        return BigDecimal(match[1].tr(",", ".")) if match && BigDecimal(match[1].tr(",", ".")) > 1
      end
      nil
    end

    # Unit words that name a container rather than a measure, in practice: a
    # "جالون" is whatever jug the supplier sells.
    CONTAINER_WORDS = %w[gallon gallons جالون جالونات].freeze

    def container_word?(name)
      normalized = name.to_s.downcase
      CONTAINER_WORDS.any? { |w| normalized.include?(w) }
    end

    def smallest_unit?(name)
      size = @review.physical_size_of(name)
      return true if size && size[:exact] && size[:amount].to_d == 1 # g / ml

      [PIECE, I18n.t("inventory.unit_labels.#{PIECE}", locale: :ar), I18n.t("inventory.unit_labels.#{PIECE}", locale: :en)]
        .map(&:downcase).include?(name.downcase)
    end

    # The simplest number within 0.1%, by significant figures: 5501.1 → 5500,
    # 12.0048 → 12, 5.5006 → 5.5, 1.7999 → 1.8 (a rate typed to 4 decimals
    # was meant as a round pack size).
    def nice(value)
      value = value.to_d
      return value if value.zero?

      magnitude = Math.log10(value.abs).floor
      (1..5).each do |figures|
        candidate = value.round(figures - 1 - magnitude).to_d
        return candidate if candidate.positive? && ((candidate - value).abs / value) <= BigDecimal("0.001")
      end
      value.round(4)
    end

    # The company's unit for a built-in name ("pieces"), matched by its name or
    # its label in either language ("قطعة"): companies rename their units. When
    # the company has none, an unsaved one the conversion creates.
    def unit_named(name)
      return Unit.new(company_id: @company.id, name: name) if @skip_unit_lookup

      @units ||= {}
      @units[name] ||= begin
        names = [name, I18n.t("inventory.unit_labels.#{name}", locale: :ar), I18n.t("inventory.unit_labels.#{name}", locale: :en)]
          .map(&:downcase).uniq
        Unit.unscoped.where(company_id: @company.id).where("LOWER(name) IN (?)", names).order(:system).last ||
          Unit.new(company_id: @company.id, name: name, system: true, active: true)
      end
    end
  end
end
