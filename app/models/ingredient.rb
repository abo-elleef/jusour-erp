# frozen_string_literal: true

class Ingredient < ApplicationRecord
  include Tenantable
  include UnitReferenced
  include MoneyInputs

  # Stock qty moves via adjustments; keep master-data history free of that noise.
  # cost_synced_at only ever moves alongside cost_per_unit_cents, which is
  # audited — recording the timestamp too would double every cost row.
  # The running average moves with every receipt; its history is the batches.
  audited associated_with: :company,
    except: %i[quantity_on_hand cost_synced_at average_cost_cents average_cost_at]

  UNITS = %w[kg g lbs oz liters ml pieces packs gallons bales].freeze
  # "derived" hands cost_per_unit_cents to
  # Inventory::SyncManufacturedCostService, which averages the ingredient's own
  # stock batches. "manual" means someone owns the number by hand and no sync
  # may touch it. Only manufacturing template outputs are ever derived.
  COST_SOURCES = %w[manual derived].freeze

  # "stock" is goods: received into batches, counted, valued, costed.
  # "service" is something a vendor bills that is not goods — delivery,
  # transport, a tax line, packaging design. It is picked on vendor invoice
  # lines like any item, but never holds stock (StockAdjustment refuses it) and
  # its invoice amount posts to its own expense account, not Purchases 5100, so
  # it stays out of stock takes, valuation and cost of goods. Turning a stock
  # item into a service goes through Inventory::ConvertToServiceItem, which
  # writes off whatever balance it still shows first.
  ITEM_TYPES = %w[stock service].freeze

  # Once the company has switched ingredient cost to the running average
  # (CompanySetting#ingredient_cost_from_average) and this ingredient has had a
  # priced receipt (its average, Inventory::RunningAverageCost, is above zero),
  # its cost follows that average and can no longer be typed. Until then —
  # switch off, never bought, or only zero-priced stock — the cost stays
  # editable, so a new or kitchen-made item can be given a starting price.
  def cost_locked?
    average_cost_cents.to_d.positive? && company.ingredient_cost_from_average?
  end

  belongs_to :ingredient_category
  # Where a service item's invoice amount is booked. Required for services.
  belongs_to :expense_category, optional: true
  # Base unit, referenced by id but exposed as a name (`ingredient.unit`).
  references_unit :unit, column: :unit_id, required: true
  # The unit stock takes, count sheets and transfers start in, and the pack the
  # mixed stock display counts in ("83 كيس + 4 قطعة"). Blank: the purchase unit.
  references_unit :count_unit, column: :count_unit_id
  # Declared before the associations below, so it runs before any of their
  # dependent rows are removed.
  before_destroy :ensure_never_used

  has_many :ingredient_units, dependent: :destroy
  accepts_nested_attributes_for :ingredient_units, allow_destroy: true,
    reject_if: ->(attrs) { attrs["unit_id"].blank? && attrs["base_units_per_unit"].blank? }
  has_many :ingredient_locations, dependent: :destroy
  has_many :locations, through: :ingredient_locations

  # Location scope — the "where" axis, separate from `ingredient_locations`
  # above (the per-location stock ledger). `all_locations` ingredients are
  # usable everywhere; otherwise they're limited to their assigned locations.
  # Mirrors User/UserLocation.
  has_many :ingredient_location_accesses, dependent: :destroy
  has_many :restricted_locations, through: :ingredient_location_accesses, source: :location
  # The one central kitchen this item may be sent to branches from, whichever
  # kitchen the request names. Blank: it leaves from the request's own source.
  # See #dedicated_source_for.
  belongs_to :supply_location, class_name: "Location", optional: true
  has_many :recipes, dependent: :destroy
  has_many :menu_items, through: :recipes
  has_many :stock_adjustments, dependent: :nullify
  has_many :stock_batches, dependent: :nullify
  has_many :supplier_ingredients, dependent: :destroy
  has_many :suppliers, through: :supplier_ingredients
  has_many :supplier_price_histories, dependent: :nullify
  has_many :stock_take_items, dependent: :nullify
  has_one :storefront_listing, dependent: :destroy
  has_many :manufacturing_template_lines, dependent: :restrict_with_error
  # A product inside a bundle can't be deleted out from under it.
  has_many :bundle_items, dependent: :restrict_with_error
  # Variants: this product as one version of a ProductFamily ("Parion A2"),
  # with one value per option of the family. Blank family = ordinary product.
  belongs_to :product_family, optional: true, inverse_of: :variants
  has_many :ingredient_option_values, dependent: :destroy, inverse_of: :ingredient
  has_many :output_manufacturing_templates, class_name: "ManufacturingTemplate",
    foreign_key: :output_ingredient_id, dependent: :restrict_with_error, inverse_of: :output_ingredient

  monetize :cost_per_unit_cents
  # Suggested selling price — a guide for sales when building customer invoices.
  monetize :selling_price_cents
  money_input :selling_price_cents

  before_validation :assign_code, on: :create
  before_validation :clear_stock_levels_for_service, on: :create

  validates :name, presence: true, uniqueness: { scope: :company_id }
  validates :code, presence: true, uniqueness: { scope: :company_id, case_sensitive: false }
  validate :unit_belongs_to_company
  validates :reorder_threshold, numericality: { greater_than_or_equal_to: 0 }
  validates :max_quantity, numericality: { greater_than_or_equal_to: 0 }
  validates :quantity_on_hand, numericality: true
  validates :shelf_life_days, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :cost_source, inclusion: { in: COST_SOURCES }
  validates :item_type, inclusion: { in: ITEM_TYPES }
  validate :service_expense_category_valid
  validate :service_switch_allowed, on: :update
  validate :main_unit_locked_after_use, on: :update
  validate :count_unit_valid
  validate :supply_location_valid
  validate :variant_combination_unique
  before_save :drop_option_values_on_family_change, if: :will_save_change_to_product_family_id?
  before_validation :discard_alternate_units_on_base_change, on: :update

  # Next auto code for an ingredient in `category`: "<CATEGORY_CODE>-NNN", where
  # NNN is the highest existing sequence for that prefix + 1. Custom codes that
  # don't match the "<prefix>-digits" shape are ignored.
  def self.next_code(category)
    prefix = category.code.to_s
    max = unscoped_by_company.where(company_id: category.company_id)
      .where("code ~ ?", "^#{prefix}-[0-9]+$")
      .maximum(Arel.sql("CAST(SUBSTRING(code FROM #{prefix.length + 2}) AS INTEGER)"))
    "#{prefix}-#{((max || 0) + 1).to_s.rjust(3, '0')}"
  end

  scope :active, -> { where(active: true) }
  # Goods only — every picker and report that deals in stock (recipes,
  # transfers, stock takes, stock levels, selling) lists from here.
  scope :stocked, -> { where(item_type: "stock") }
  scope :services, -> { where(item_type: "service") }
  # Stock products with no selling price yet (0 means not set).
  scope :without_selling_price, -> { where(selling_price_cents: ..0) }
  # Goods no active vendor is the main vendor of, so they are on no vendor's page
  # or purchase request: either nobody supplies them yet, or several vendors do
  # and none was chosen. Something we manufacture needs no vendor, so it only
  # counts once vendors are linked to it.
  scope :without_main_vendor, lambda {
    main = SupplierIngredient.main_vendor.where(supplier_id: Supplier.active.select(:id))
    made = ManufacturingTemplate.where.not(output_ingredient_id: nil)
    linked = SupplierIngredient.select(:ingredient_id)
    stocked.where.not(id: main.select(:ingredient_id))
      .and(where.not(id: made.select(:output_ingredient_id)).or(where(id: linked)))
  }
  scope :low_stock, -> { where("quantity_on_hand <= reorder_threshold") }
  scope :out_of_stock, -> { where("quantity_on_hand <= 0") }
  scope :above_zero, -> { where("ingredients.quantity_on_hand > 0") }
  scope :below_zero, -> { where("ingredients.quantity_on_hand < 0") }
  # The rows whose status badge reads "Low": at or under the reorder threshold
  # but not yet out. Unlike low_stock, it leaves out the out-of-stock rows (they
  # have their own count), and with them every item whose threshold was never
  # set — at zero such an item is out, above zero it is fine.
  scope :below_reorder, lambda {
    where("ingredients.quantity_on_hand > 0 AND ingredients.quantity_on_hand <= ingredients.reorder_threshold")
  }
  scope :expiring_soon, lambda { |days = StockBatch::EXPIRING_SOON_DAYS|
    where(id: StockBatch.expiring_soon(days).select(:ingredient_id))
  }

  def self.ransackable_attributes(_auth_object = nil)
    %w[name code active quantity_on_hand reorder_threshold max_quantity ingredient_category_id shelf_life_days item_type]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[ingredient_category]
  end

  def service?
    item_type == "service"
  end

  def variant?
    product_family_id.present?
  end

  # This variant's values in its family's option order (nil where it has none).
  def variant_values
    return [] unless product_family

    by_option = ingredient_option_values.index_by(&:product_option_id)
    product_family.product_options.map { |option| by_option[option.id]&.product_option_value }
  end

  # "A2", "blue · 016"; a dash for an option it has no value for.
  def variant_label
    variant_values.map { |v| v&.name || "—" }.join(" · ")
  end

  def variant_combination_key
    ProductFamily.combination_key(ingredient_option_values.map(&:product_option_value_id))
  end

  def stocked?
    !service?
  end

  # Why this item cannot become a service, as translated sentences: something
  # still draws it from stock or sells it. Empty when it is free to switch.
  # A remaining balance is not a blocker — the conversion writes it off.
  def service_blockers
    checks = {
      recipes: recipes.exists?,
      modifier_recipes: ModifierRecipe.where(ingredient_id: id).exists?,
      combination_recipes: CombinationRecipeLine.where(ingredient_id: id).exists?,
      manufacturing: manufacturing_template_lines.exists? || output_manufacturing_templates.exists?,
      storefront: storefront_listing.present?,
      transfer_templates: StockTransferTemplateLine.where(ingredient_id: id).exists?
    }
    checks.select { |_, used| used }.keys.map do |key|
      I18n.t("activerecord.errors.models.ingredient.service_blockers.#{key}")
    end
  end

  # A service holds no stock, so it is never low or out (no red rows, no alerts).
  def low_stock?
    return false if service?

    quantity_on_hand <= reorder_threshold
  end

  # True when any supplier of this ingredient is flagged "daily fresh — no stock
  # alerts", so stock notifications are silenced for it (its stock status and
  # low-stock reports are unaffected — this only gates the alert).
  def stock_alerts_suppressed?
    suppliers.where(skip_stock_alerts: true).exists?
  end

  def out_of_stock?
    return false if service?

    quantity_on_hand <= 0
  end

  def near_low_stock?
    return false if reorder_threshold.zero?

    quantity_on_hand <= reorder_threshold * 1.2 && !low_stock?
  end

  def stock_status
    return :out if out_of_stock?
    return :low if low_stock?
    return :near if near_low_stock?

    :ok
  end

  # On-hand can go negative — an unrestricted transfer or consumption can push it
  # below zero (see StockTransferLine#source_on_hand_short?). That is a data
  # problem, not negative money: valuing it as a credit would quietly shrink the
  # whole store's reported value. Floor the value at zero and let the quantity
  # column show the negative so it still gets noticed and corrected.
  def stock_value_cents
    value_cents_of(quantity_on_hand)
  end

  # The same valuation for any quantity of it, e.g. one branch's on-hand.
  def value_cents_of(quantity)
    quantity = quantity.to_d
    return 0 if quantity.negative?

    (quantity * cost_per_unit_cents.to_d).round
  end

  # All units this ingredient can be measured in: its base unit plus any
  # configured alternate units. The base unit is always first.
  def available_units
    [unit] + ingredient_units.map(&:unit).reject { |u| u == unit }
  end

  # The same list as Unit records (base first) — for building id-based dropdowns.
  def available_unit_records
    ([unit_ref] + ingredient_units.map(&:unit_ref)).compact.uniq
  end

  def available_unit_ids
    available_unit_records.map(&:id)
  end

  # How many base units one of `for_unit` equals. The base unit is factor 1.
  # Accepts canonical Unit#name or a translated display label (e.g. "قطعة" for "pieces").
  def base_units_per(for_unit)
    resolved = canonicalize_unit(for_unit)
    return 1.to_d if resolved.blank? || resolved == unit

    row = ingredient_units.detect { |iu| iu.unit == resolved }
    row&.base_units_per_unit&.to_d
  end

  # Convert a quantity entered in `from_unit` into the base unit.
  def to_base(quantity, from_unit)
    factor = base_units_per(from_unit)
    raise ArgumentError, "Unknown unit #{from_unit.inspect} for #{name}" if factor.nil?

    quantity.to_d * factor
  end

  # Convert a base-unit quantity into `to_unit` for display.
  def from_base(quantity, to_unit)
    factor = base_units_per(to_unit)
    raise ArgumentError, "Unknown unit #{to_unit.inspect} for #{name}" if factor.nil?

    quantity.to_d / factor
  end

  # ---- Units shown and entered ---------------------------------------------

  # Unit a new line starts in on vendor invoices, transfers, stock takes and
  # count sheets: the count unit when one is set, else the main unit (user's
  # rule, 2026-11-26). Purchase requests keep using the purchase unit.
  def default_count_unit
    return count_unit if count_unit.present? && available_units.include?(count_unit)

    unit
  end

  # A cost per main unit (cents) restated in every unit: [[unit, cents], ...],
  # biggest pack first, down to the main unit, so the costs always read from
  # dearest to cheapest. Used by the list's cost
  # column and the Purchases tab's average cost. Works off the loaded
  # ingredient_units, so it adds no query when they are preloaded.
  def unit_costs(cents_per_main_unit)
    return [] if cents_per_main_unit.nil?

    count = default_count_unit
    available_units
      .filter_map { |u| (factor = base_units_per(u)) && [u, factor] }
      .sort_by { |u, factor| [-factor, u == count ? 0 : 1] }
      .map { |u, factor| [u, ::Inventory::UnitCost.round(cents_per_main_unit.to_d * factor)] }
  end

  # available_units with `first` moved to the front — a picker's first option
  # is the one a new row starts in.
  def units_starting_with(first)
    first.present? && available_units.include?(first) ? [first] + (available_units - [first]) : available_units
  end

  # The pack a mixed stock figure counts in: the default count unit when it is
  # an alternate, else the largest alternate. nil when the ingredient only has
  # its main unit.
  def display_pack_unit_record
    name = default_count_unit
    row = ingredient_units.detect { |iu| iu.unit == name } if name != unit
    row || ingredient_units.max_by { |iu| iu.base_units_per_unit.to_d }
  end

  # The unit a price is quoted in on price-change alerts: the purchase unit when
  # one is set, else the biggest unit (user's rule, 2026-12-17). A price per
  # gram is too small to read.
  def price_unit
    purchase_unit_record&.unit || available_units.max_by { |u| base_units_per(u) || 0 }
  end

  # A main-unit quantity as [whole packs, pack unit, leftover main units].
  # 1000 pieces with a 12-piece bag → [83, "كيس", 4]. The sign stays on both
  # parts (-1000 → [-83, "كيس", -4]). With no pack (or a pack smaller than the
  # main unit, from before the units rule) → [nil, nil, quantity].
  def split_quantity(quantity)
    quantity = quantity.to_d
    row = display_pack_unit_record
    factor = row&.base_units_per_unit.to_d
    return [nil, nil, quantity] if row.nil? || factor < 1

    sign = quantity.negative? ? -1 : 1
    packs = (quantity.abs / factor).floor
    rest = quantity.abs - (packs * factor)
    [sign * packs, row.unit, sign * rest]
  end

  # A main-unit quantity counted in `pack`, then each smaller alternate unit
  # in turn, then the main unit: 2830 pieces with a 372-piece carton and a
  # 31-piece bag → [[7, "carton"], [7, "bag"], [9, "pieces"]] (user's rule,
  # 2026-11-30). Empty steps are left out and only the first part carries the
  # sign; zero reads as [[0, pack unit]].
  def split_into_units(quantity, pack)
    quantity = quantity.to_d
    pack_factor = pack.base_units_per_unit.to_d
    smaller = ingredient_units.select { |iu| iu.base_units_per_unit.to_d > 1 && iu.base_units_per_unit.to_d < pack_factor }
    rest = quantity.abs
    parts = ([pack] + smaller.sort_by { |iu| -iu.base_units_per_unit.to_d }).filter_map do |row|
      count = (rest / row.base_units_per_unit.to_d).floor
      next if count.zero?

      rest -= count * row.base_units_per_unit.to_d
      [count, row.unit]
    end
    parts << [rest, unit] if rest.nonzero?
    return [[0, pack.unit]] if parts.empty?

    parts[0] = [-parts[0][0], parts[0][1]] if quantity.negative?
    parts
  end

  # Tables whose rows record that a product was really used: stock, documents
  # and recipes. Deleting it would break or empty them.
  USAGE_MODELS = %w[
    StockAdjustment StockBatch StockTakeItem StockTransferLine StockTransferTemplateLine
    VendorInvoiceLine VendorCreditNoteLine CustomerInvoiceLine CreditNoteLine
    SupplierPriceHistory Recipe ModifierRecipe CombinationRecipeLine
    ManufacturingTemplateLine BundleItem
  ].freeze

  # Only a product that was never used can be deleted; the rest are made
  # inactive instead, so their history stays whole.
  def deletable?
    return true unless persisted?

    quantity_on_hand.to_d.zero? &&
      ingredient_locations.where.not(quantity_on_hand: 0).none? &&
      ManufacturingTemplate.unscoped.where(output_ingredient_id: id).or(ManufacturingTemplate.unscoped.where(main_ingredient_id: id)).none? &&
      USAGE_MODELS.none? { |name| name.constantize.unscoped.where(ingredient_id: id).exists? }
  end

  # True once anything is stored in the main unit: stock, movements, batches,
  # recipes or manufacturing. From then on only the units setup page (which
  # converts all of it) may change the main unit.
  def main_unit_in_use?
    return false unless persisted?

    quantity_on_hand.to_d.nonzero? ||
      StockAdjustment.where(ingredient_id: id).exists? ||
      StockBatch.where(ingredient_id: id).exists? ||
      Recipe.where(ingredient_id: id).exists? ||
      ModifierRecipe.unscoped.where(ingredient_id: id).exists? ||
      CombinationRecipeLine.unscoped.where(ingredient_id: id).exists? ||
      ManufacturingTemplateLine.where(ingredient_id: id).exists? ||
      ManufacturingTemplate.where(output_ingredient_id: id).exists?
  end

  # Alternate unit flagged for vendor purchase requests; nil when using the base unit.
  def purchase_unit_record
    ingredient_units.find(&:purchase_unit?)
  end

  # Unit name used on purchase requests (alternate purchase unit, or base when unset).
  def purchase_unit
    purchase_unit_record&.unit || unit
  end

  # Map a unit name or I18n label onto one of this ingredient's available units.
  def canonicalize_unit(for_unit)
    return unit if for_unit.blank?

    str = for_unit.to_s
    return str if available_units.include?(str)

    available_units.find { |u| self.class.unit_display_label(u) == str } || str
  end

  def self.unit_display_label(name)
    I18n.t("inventory.unit_labels.#{name}", default: name.to_s)
  end

  # The location ids this ingredient may be used at — every active company
  # location when global, otherwise just its assigned set.
  def accessible_location_ids
    all_locations? ? Location.active.ids : restricted_location_ids
  end

  def can_access_location?(location)
    return true if all_locations?

    location_id = location.respond_to?(:id) ? location.id : location
    restricted_location_ids.include?(location_id)
  end

  # The kitchen that must send this item instead of `from`, or nil when `from`
  # is right. Only a central kitchen supplying a branch is redirected: returns,
  # branch-to-branch moves and transfers between kitchens go as written.
  def dedicated_source_for(from:, to:)
    return if supply_location_id.blank? || from.blank? || to.blank?
    return unless from.central_kitchen? && to.branch?
    return if supply_location_id == from.id
    return unless supply_location&.active? && supply_location.central_kitchen?

    supply_location
  end

  private

  def supply_location_valid
    return if supply_location_id.blank?

    if will_save_change_to_supply_location_id? &&
       !(supply_location&.central_kitchen? && supply_location.company_id == company_id)
      errors.add(:supply_location_id, :must_be_central_kitchen)
    elsif supply_location && !can_access_location?(supply_location)
      errors.add(:supply_location_id, :outside_location_scope)
    end
  end

  # A new service item starts with no stock and nothing to reorder.
  def clear_stock_levels_for_service
    return unless service?

    self.quantity_on_hand = 0
    self.reorder_threshold = 0
    self.max_quantity = 0
  end

  def service_expense_category_valid
    return unless service?

    if expense_category.blank?
      errors.add(:expense_category_id, :blank)
    elsif expense_category.company_id != company_id
      errors.add(:expense_category_id, :invalid)
    end
  end

  # The stock → service step itself is Inventory::ConvertToServiceItem's job:
  # it writes off the balance first. A plain update that tries it with stock
  # still on hand, or while a recipe or listing still uses the item, is refused.
  def service_switch_allowed
    return unless will_save_change_to_item_type? && service?

    service_blockers.each { |msg| errors.add(:item_type, msg) }
    return unless ingredient_locations.where.not(quantity_on_hand: 0).exists?

    errors.add(:item_type, :stock_on_hand)
  end

  def unit_belongs_to_company
    return if unit_ref.blank? || company.blank?
    return if unit_ref.company_id == company_id

    errors.add(:unit, :not_available)
  end

  def ensure_never_used
    return if deletable?

    errors.add(:base, :used_cannot_delete)
    throw :abort
  end

  def main_unit_locked_after_use
    return unless will_save_change_to_unit_id?
    return unless self.class.unscoped.find(id).main_unit_in_use?

    errors.add(:unit, :locked_after_use)
  end

  def count_unit_valid
    return if count_unit_ref.blank?
    return if count_unit_id == unit_id || ingredient_units.any? { |iu| iu.unit_id == count_unit_id && !iu.marked_for_destruction? }

    errors.add(:count_unit, :invalid)
  end

  # When the base unit changes, drop any alternate units: their
  # "N base units per unit" factors are meaningless against the new base and
  # can't be recomputed automatically. The user re-adds them if still needed.
  # Only reachable while nothing is stored in the main unit yet
  # (main_unit_locked_after_use); Inventory::RebaseIngredient handles the rest.
  def discard_alternate_units_on_base_change
    return unless persisted? && unit_id_changed?

    ingredient_units.each(&:mark_for_destruction)
  end

  # Two variants of one family may not have the same values: the picker could
  # not tell them apart. Variants with no values yet are left alone.
  def variant_combination_unique
    return unless product_family_id
    return if (values = ingredient_option_values.reject(&:marked_for_destruction?)).empty?

    key = ProductFamily.combination_key(values.map(&:product_option_value_id))
    clash = Ingredient.where(product_family_id: product_family_id).where.not(id: id)
      .includes(:ingredient_option_values)
      .find { |other| other.variant_combination_key == key }
    errors.add(:base, :variant_combination_taken, name: clash.name) if clash
  end

  # Values belong to the old family's options; leaving or changing family drops them.
  def drop_option_values_on_family_change
    return if new_record?

    IngredientOptionValue.where(ingredient_id: id)
      .where.not(product_option_id: ProductOption.where(product_family_id: product_family_id).select(:id))
      .delete_all
  end

  def assign_code
    self.code = self.class.next_code(ingredient_category) if code.blank? && ingredient_category
  end

  def assign_company
    self.company ||= ingredient_category&.company || Current.company
  end
end
