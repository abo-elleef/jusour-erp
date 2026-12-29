# frozen_string_literal: true

# One day's totals for a public landing page and the ad (source) that led to it.
# Not tenant data: these are Jusour's own pages, read in the super admin.
class LandingCount < ApplicationRecord
  PAGES = %w[welcome distribution restaurants pricing distribution_pricing restaurants_pricing].freeze
  EVENTS = %i[visits whatsapp_clicks].freeze
  DIRECT = "direct"
  OTHER = "other"
  TIME_ZONE = "Africa/Cairo"

  # The source comes from the address, so anyone can invent one. Past this many
  # in a day, new ones are added together under OTHER.
  MAX_SOURCES_PER_DAY = 50

  validates :page, inclusion: { in: PAGES }

  def self.today = Time.current.in_time_zone(TIME_ZONE).to_date

  # "facebook/dental-jan" from an ad's utm_source and utm_campaign.
  def self.source_from(params)
    parts = [params[:utm_source], params[:utm_campaign]].map do |value|
      value.is_a?(String) ? value.downcase.gsub(/[^a-z0-9_-]+/, "-").gsub(/\A-+|-+\z/, "").first(40) : ""
    end
    parts.compact_blank.join("/").presence || DIRECT
  end

  # Adds one. A failure is logged, never shown: counting must not cost a visitor.
  def self.add!(event, page:, source:)
    raise ArgumentError, "unknown event #{event}" unless EVENTS.include?(event)

    column = connection.quote_column_name(event)
    transaction(requires_new: true) do
      upsert({ page: page, source: kept_source(source), counted_on: today, event => 1 },
             unique_by: %i[counted_on page source],
             on_duplicate: Arel.sql("#{column} = landing_counts.#{column} + 1, updated_at = CURRENT_TIMESTAMP"))
    end
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.error("LandingCount: #{e.class}: #{e.message}")
  end

  def self.kept_source(source)
    known = where(counted_on: today).distinct.pluck(:source)
    known.include?(source) || known.size < MAX_SOURCES_PER_DAY ? source : OTHER
  end
  private_class_method :kept_source
end
