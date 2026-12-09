# frozen_string_literal: true

# One POS upsell suggestion: "when the order has a chicken meal and no drink,
# suggest Cola (Medium)". The register checks the rules in the browser when the
# cashier places or charges an order (pos/upsell.js), so the popup opens with no
# round trip, and only when a rule matches.
class UpsellRule < ApplicationRecord
  include Tenantable

  # Matches what the popup can show at once (keys 1-4).
  MAX_SHOWN = 4

  belongs_to :menu_item
  # The choice the suggestion comes with (Cola → Medium), so accepting it never
  # opens the add popup.
  belongs_to :modifier, optional: true
  has_many :upsell_events, dependent: :nullify

  validate :modifier_belongs_to_item
  validate :required_choice_picked

  before_validation :clean_id_lists

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :created_at) }

  def every_order? = trigger_menu_item_ids.empty?

  # What the register needs to decide and show the suggestion at this branch, or
  # nil when the item can't be sold there. The price comes from the same
  # resolver the cart uses, so it includes the branch price and any promo.
  def pos_payload(location)
    line = Orders::ResolveLine.call(location: location, menu_item_id: menu_item_id,
                                    modifier_ids: [modifier_id].compact)
    return nil if modifier_id && line.modifiers.none?

    {
      id: id,
      menu_item_id: menu_item_id,
      modifier_id: modifier_id,
      label: [menu_item.name, modifier&.name].compact.join(" – "),
      item_name: menu_item.name,
      modifier_name: modifier&.name,
      price_cents: line.line_total_cents - line.discount_cents,
      trigger_menu_item_ids: trigger_menu_item_ids,
      skip_menu_item_ids: skip_menu_item_ids
    }
  rescue Orders::ResolveLine::Invalid
    nil
  end

  def self.pos_payload(location)
    return [] if location.blank?

    active.ordered.includes(:modifier, menu_item: [:category, :location_menu_items])
          .filter_map { |rule| rule.pos_payload(location) }
  end

  # For the online menu and the call-center screen (online_order_controller.js):
  # the rules whose item is on that menu, plus each combo's items so a combo in
  # the cart can trigger a rule.
  # channel: :call_center or :online — off in the settings means no rules.
  def self.menu_payload(location, menu_items:, combos:, channel:)
    settings = UpsellSettings.current
    on_menu = menu_items.map(&:id).to_set
    rules = settings.enabled?(channel) ? pos_payload(location).select { |rule| on_menu.include?(rule[:menu_item_id]) } : []
    {
      rules: rules,
      max_shown: settings.max_shown,
      combos: combos.to_h { |combo| [combo.id, combo.combo_items.map(&:menu_item_id)] }
    }
  end

  # What the online menu or call center sends back: rule ids, at most MAX_SHOWN
  # shown, accepted among them, only this company's active rules.
  def self.clean_shown(raw)
    raw = (raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h).with_indifferent_access
    shown = active.where(id: Array(raw[:shown]).map(&:to_s).first(UpsellSettings.current.max_shown)).pluck(:id)
    return {} if shown.empty?

    { "shown" => shown, "accepted" => Array(raw[:accepted]).map(&:to_s) & shown }
  end

  private

  def clean_id_lists
    %i[trigger_menu_item_ids skip_menu_item_ids].each do |attr|
      self[attr] = Array(self[attr]).compact_blank.uniq
    end
  end

  def modifier_belongs_to_item
    return if modifier.nil? || menu_item.nil?
    return if menu_item.modifier_group_ids.include?(modifier.modifier_group_id)

    errors.add(:modifier_id, :not_on_item)
  end

  # A size the kitchen needs (a required group) must come with the suggestion:
  # the cashier presses one key and there is no popup to ask.
  def required_choice_picked
    return if menu_item.nil? || modifier.present?

    errors.add(:modifier_id, :required_for_item) if menu_item.orderable_modifier_groups.any?(&:required)
  end
end
