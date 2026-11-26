# frozen_string_literal: true

module Inventory
  # Runs a UnitRebaseRun: one RebaseIngredient per approved ingredient, each in
  # its own transaction, so one failure never blocks the others.
  class RebaseIngredientsJob < ApplicationJob
    queue_as :default

    def perform(run_id)
      run = UnitRebaseRun.unscoped.find(run_id)
      return unless run.status == "queued"

      with_company(run.company) do
        Audited.store[:current_user] = run.user
        run.update!(status: "running", started_at: Time.current)
        results = run.items.map { |item| convert(item) }
        run.update!(status: "done", results: results, finished_at: Time.current)
      rescue StandardError => e
        Rails.logger.error("[RebaseIngredientsJob] run=#{run_id} #{e.class}: #{e.message}")
        Rollbar.error(e, unit_rebase_run_id: run_id) if defined?(Rollbar)
        run.update!(status: "failed", finished_at: Time.current)
      ensure
        Audited.store.delete(:current_user)
      end
    end

    private

    def convert(item)
      ingredient = Ingredient.find(item["ingredient_id"])
      base = { "ingredient_id" => ingredient.id, "name" => ingredient.name, "from" => ingredient.unit }
      unit = resolve_unit(item)
      result = RebaseIngredient.call(ingredient: ingredient, new_unit: unit,
        per_old_unit: item["per_old_unit"], user: Audited.store[:current_user])
      base.merge("ok" => true, "to" => result.new_unit, "per_old_unit" => result.per_old_unit.to_s("F"),
        "snaps" => result.snaps.size)
    rescue RebaseIngredient::Error, ActiveRecord::ActiveRecordError, ArgumentError => e
      (base || { "ingredient_id" => item["ingredient_id"] }).merge("ok" => false, "error" => e.message)
    end

    # An existing unit by id, or a built-in one ("ml") the page offered to create.
    def resolve_unit(item)
      return Unit.find(item["unit_id"]) if item["unit_id"].present?

      Unit.where("LOWER(name) = ?", item["unit_name"].to_s.downcase).first ||
        Unit.create!(name: item["unit_name"], system: true, active: true)
    end
  end
end
