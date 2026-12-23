# frozen_string_literal: true

module DayReview
  module Doors
    # Changes to how the business is set up: items and prices, recipes,
    # ingredients and units, staff accounts, categories, settings and treasuries,
    # the storefront. Read from the audit trail by the time each change was made
    # (setup records have no document date). Documents (vouchers, expenses,
    # invoices...) are audited too but have their own doors, so they are left out.
    class Setup < Door
      door key: "setup", permission: "settings:general"

      AREAS = {
        "items" => %w[MenuItem ModifierGroup Modifier MenuPromo CheapestFreeOffer Bundle BundleItem ProductFamily ProductOption ProductOptionValue OptionPreset],
        "recipes" => %w[Recipe ModifierRecipe CombinationRecipe CombinationRecipeLine ManufacturingTemplate ManufacturingTemplateLine],
        "ingredients" => %w[Ingredient IngredientLocation StockBatch],
        "staff" => %w[User],
        "categories" => %w[Category IngredientCategory ExpenseCategory IncomeCategory],
        "settings" => %w[CompanySetting Treasury],
        "storefront" => %w[Storefront StorefrontSection StorefrontListing StorefrontPage StorefrontCategory]
      }.freeze
      TYPES = AREAS.values.flatten.freeze
      AREA_OF = AREAS.flat_map { |area, types| types.map { |type| [type, area] } }.to_h.freeze

      STOCK_LEVEL_ONLY_SQL = <<~SQL.squish.freeze
        audits.auditable_type = 'IngredientLocation' AND audits.action = 'update'
        AND COALESCE(audits.audited_changes, '{}'::jsonb) ? 'quantity_on_hand'
        AND COALESCE(audits.audited_changes, '{}'::jsonb) - 'quantity_on_hand' = '{}'::jsonb
      SQL

      # Item price fields: a change to one of these moves the takings of every sale after it.
      PRICE_FIELDS = %w[base_price_cents price_cents price_adjustment_cents promo_price_cents].freeze
      # Fields of a staff account that decide what the person may do.
      ACCESS_FIELDS = %w[role role_id active all_locations].freeze

      def figures
        [
          figure(:changes, changes.count),
          figure(:created, changes.where(action: "create").count),
          figure(:people, changes.where.not(user_id: nil).distinct.count(:user_id))
        ]
      end

      def flags
        [
          flag(:price_changes, price_changes.count, filter: "items"),
          flag(:recipe_changes, changes.where(auditable_type: AREAS["recipes"]).count, filter: "recipes"),
          flag(:main_unit_changes, changes.where(auditable_type: "Ingredient", action: "main_unit_changed").count, filter: "ingredients"),
          flag(:staff_access_changes, staff_access_changes.count, filter: "staff"),
          flag(:records_deleted, changes.where(action: "destroy").count, filter: "all")
        ].select { |f| f.count.positive? }
      end

      def filters
        areas = AREAS.keys
        areas -= %w[storefront] unless Current.company&.feature_enabled?(:storefront)
        %w[all] + areas
      end

      def rows(filter:, sort: nil, direction: nil)
        scope = filter == "all" || !AREAS.key?(filter) ? changes : changes.where(auditable_type: AREAS[filter])
        scope.preload(:user, :auditable, :associated).reorder(created_at: direction == "asc" ? :asc : :desc, id: :desc)
      end

      def totals(filter:) = {}

      def self.area_of(type) = AREA_OF[type]

      private

      # Audits are company-wide (no branch), stamped with the company at write
      # time; created_at is when the change was made.
      # Every sale moves a branch's stock level and audits it; those rows are
      # stock movement, not setup, so a change to the level alone is left out.
      def changes
        Audited::Audit.where(company_id: Current.company&.id, created_at: entered_window, auditable_type: TYPES)
          .where.not(STOCK_LEVEL_ONLY_SQL)
      end

      def price_changes
        changes.where(auditable_type: AREAS["items"], action: "update")
          .where("audits.audited_changes ?| array[:fields]", fields: PRICE_FIELDS)
      end

      def staff_access_changes
        users = changes.where(auditable_type: "User")
        users.where(action: %w[create destroy])
          .or(users.where(action: "update").where("audits.audited_changes ?| array[:fields]", fields: ACCESS_FIELDS))
      end
    end
  end
end
