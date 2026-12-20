# frozen_string_literal: true

# The stages an order passes through and when each one happened:
#
#   placed -> sent to kitchen -> started -> ready -> picked up -> delivered
#
# Started, ready and completed are stamped by the status events on Order. Picked
# up and delivered are not statuses: a cashier may complete an order before the
# driver is back, so they are marked on their own and change nothing else (not
# payment, stock or the shift close).
module OrderStages
  extend ActiveSupport::Concern

  STAMPED = %w[prep_started ready picked_up delivered completed].freeze
  # How long after it was placed an order can still be marked picked up or
  # delivered. Later than this the press says nothing about the delivery.
  DELIVERY_MARK_WINDOW = 24.hours

  Stage = Struct.new(:key, :at, :user, :seconds, keyword_init: true)

  included do
    STAMPED.each { |stage| belongs_to :"#{stage}_by", class_name: "User", optional: true }
  end

  # The delivery step a press would record next: "picked_up", "delivered" or nil.
  def next_delivery_stage
    return unless delivery? && !draft? && !cancelled?
    return if placed_at.nil? || placed_at < DELIVERY_MARK_WINDOW.ago
    return "picked_up" if picked_up_at.nil?

    "delivered" if delivered_at.nil?
  end

  # Records the step if it is the next one. A second press (two registers, a
  # double tap) changes nothing: the first time stands.
  def mark_delivery_stage!(stage, by:)
    with_lock do
      next false unless next_delivery_stage == stage.to_s

      stamp_stage(stage, by)
      save!
    end
  end

  # Every stage reached, oldest first, each with the time since the one before.
  def stage_timeline
    reached = [Stage.new(key: "placed", at: placed_at, user: user), Stage.new(key: "sent_to_kitchen", at: kitchen_sent_at)]
    reached += STAMPED.map { |stage| Stage.new(key: stage, at: self[:"#{stage}_at"], user: public_send(:"#{stage}_by")) }
    reached = reached.select(&:at).sort_by.with_index { |stage, index| [stage.at, index] }
    reached.each_cons(2) { |before, stage| stage.seconds = stage.at - before.at }
    reached
  end

  private

  def stamp_stage(stage, by)
    self[:"#{stage}_at"] = Time.current
    self[:"#{stage}_by_id"] = by&.id
  end
end
