# frozen_string_literal: true

module Inventory
  # Records the production a branch did but nobody wrote down, for templates
  # marked automatic there (ManufacturingTemplateLocation).
  #
  # The amount is what left the branch's stock of the output item that business
  # day (sales by recipe, waste, transfers out; less anything transferred in),
  # minus runs already recorded for the day. It is also never more than the
  # balance is short by now, so stock left from the day before is used first,
  # and an old negative balance is left for a stock count to settle instead of
  # being cooked in one go.
  #
  # Safe to run again for the same day: only what is still missing is added,
  # which also picks up orders completed late.
  class AutomaticManufacturingService
    # A count corrects the balance; it is not stock being used.
    IGNORED_TYPES = (StockReconciliationService::COUNT_TYPES + %w[production_consumption production_output]).freeze
    # Days before the asked one that are checked again.
    LOOKBACK_DAYS = 2
    # A batch that is already used up by the time it is recorded still needs one.
    FALLBACK_SHELF_LIFE_DAYS = 1

    # The day and the few before it, so a missed night heals itself.
    def self.catch_up(location:, through:, user: nil)
      ((through - LOOKBACK_DAYS)..through).flat_map do |date|
        new(location: location, business_date: date, user: user).call
      end
    end

    # Bring the branch up to date before its stock is counted: otherwise the
    # raw items cooked today are counted as missing.
    def self.before_count(location)
      catch_up(location: location, through: BusinessDay.current_date(location: location))
    end

    def initialize(location:, business_date:, user: nil)
      @location = location
      @business_date = business_date.to_date
      @user = user
    end

    # The runs recorded, oldest first.
    def call
      return [] if templates.empty? || author.nil?

      runs = []
      previous = input_balances
      ActiveRecord::Base.transaction do
        # Two passes at once would both cook the same shortage. Not a plain
        # FOR UPDATE, which would hold up every new order at the branch.
        Location.lock("FOR NO KEY UPDATE").find(@location.id)

        # One template's output can be another's input, so go round again until
        # nothing more is needed.
        templates.size.times do
          recorded = templates.filter_map { |template| record(template) }
          break if recorded.empty?

          runs.concat(recorded)
        end
      end
      notify_short_inputs(previous) if runs.any?
      runs
    end

    private

    def templates
      @templates ||= ManufacturingTemplate.active.ordered
        .joins(:manufacturing_template_locations)
        .merge(ManufacturingTemplateLocation.automatic.where(location_id: @location.id, automatic_since: ..@business_date))
        .includes(:output_ingredient, :main_ingredient, manufacturing_template_lines: :ingredient)
        .to_a
    end

    # One template that cannot run must not stop the others.
    def record(template)
      quantity = quantity_needed(template.output_ingredient)
      return unless quantity.positive?

      ActiveRecord::Base.transaction(requires_new: true) do
        RunManufacturingService.new(**run_attributes(template, quantity)).call
      end
    rescue RunManufacturingService::Error, ActiveRecord::RecordInvalid, ArgumentError => e
      Rails.logger.error("[AutomaticManufacturing] template=#{template.id} location=#{@location.id} " \
                         "date=#{@business_date} #{e.class}: #{e.message}")
      Rollbar.error(e, template_id: template.id, location_id: @location.id) if defined?(Rollbar)
      nil
    end

    def run_attributes(template, quantity)
      runs_count = quantity / template.base_yield_quantity
      attributes = {
        template: template, user: author, location: @location, occurred_on: @business_date,
        shelf_life_days: template.output_ingredient.shelf_life_days || FALLBACK_SHELF_LIFE_DAYS,
        automatic: true
      }
      if template.main_ingredient_controlled? && template.main_line
        attributes.merge(main_input_quantity: template.main_line.base_quantity_used * runs_count,
                         main_input_unit: template.main_ingredient.unit)
      else
        attributes.merge(runs_count: runs_count)
      end
    end

    def quantity_needed(ingredient)
      movements = StockAdjustment.where(ingredient_id: ingredient.id, location_id: @location.id)
      moved = movements.on_business_days(@business_date, @business_date)
        .where.not(adjustment_type: IGNORED_TYPES).sum(:quantity_delta).to_d
      # Runs are read by their production date: the rows of a run recorded
      # after midnight are written on the next day.
      produced = movements.where(source_type: "ManufacturingRun", source_id: day_run_ids).sum(:quantity_delta).to_d
      short_by = -BatchLedger.balance_at(ingredient, @location)

      [-(moved + produced), short_by].min.round(3)
    end

    def day_run_ids
      ManufacturingRun.where(location_id: @location.id, occurred_on: @business_date).select(:id)
    end

    # Runs need an author; these belong to no one person, so they are filed
    # under the owner, like the daily sales entry.
    def author
      @author ||= @user || User.where(company_id: @location.company_id, role: "owner").first
    end

    def input_balances
      ids = templates.flat_map { |template| template.manufacturing_template_lines.map(&:ingredient_id) }
      IngredientLocation.where(location_id: @location.id, ingredient_id: ids).pluck(:ingredient_id, :quantity_on_hand).to_h
    end

    # An input that goes below zero here means a transfer was not recorded or a
    # recipe amount is wrong. Told once, when it crosses zero.
    def notify_short_inputs(previous)
      short = input_balances.select { |id, balance| balance.negative? && !previous[id].to_d.negative? }.keys
      return if short.empty?

      NotifyService.deliver_to_managers(
        message_key: "automatic_manufacturing_short",
        message_params: { location: @location.name, items: Ingredient.where(id: short).order(:name).pluck(:name).join("، ") },
        path: Rails.application.routes.url_helpers.admin_inventory_manufacturing_runs_path
      )
    end
  end
end
