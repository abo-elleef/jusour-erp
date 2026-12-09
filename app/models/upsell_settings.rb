# frozen_string_literal: true

# The company's upsell settings (columns on company_settings, edited on
# Menu > Upsell). A company that never saved them gets the column defaults:
# every channel on, up to 4 suggestions, on both Place and Charge.
class UpsellSettings
  CHANNELS = %w[pos call_center online].freeze
  TRIGGERS = %w[both place charge].freeze
  MAX_RANGE = (1..UpsellRule::MAX_SHOWN)

  # Register buttons (data-pos-shortcut) that open the popup, per trigger.
  SHORTCUTS = { "both" => %w[place-order charge], "place" => %w[place-order], "charge" => %w[charge] }.freeze

  attr_reader :row

  def self.current
    new(CompanySetting.current_or_initialize)
  end

  def initialize(row)
    @row = row
  end

  def enabled?(channel) = row.public_send(:"upsell_#{channel}_enabled")
  def max_shown = row.upsell_max_shown.to_i.clamp(MAX_RANGE.min, MAX_RANGE.max)
  def pos_trigger = TRIGGERS.include?(row.upsell_pos_trigger) ? row.upsell_pos_trigger : "both"
  def pos_shortcuts = SHORTCUTS.fetch(pos_trigger)

  # For the registers and the checkout: the popup's limit and buttons.
  def payload = { max_shown: max_shown, shortcuts: pos_shortcuts }

  def update(params)
    CHANNELS.each do |channel|
      key = :"upsell_#{channel}_enabled"
      row.public_send(:"#{key}=", ActiveModel::Type::Boolean.new.cast(params[key])) if params.key?(key)
    end
    row.upsell_max_shown = params[:upsell_max_shown].to_i.clamp(MAX_RANGE.min, MAX_RANGE.max) if params.key?(:upsell_max_shown)
    row.upsell_pos_trigger = params[:upsell_pos_trigger] if TRIGGERS.include?(params[:upsell_pos_trigger])
    row.save
  end
end
