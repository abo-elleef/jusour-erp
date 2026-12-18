# frozen_string_literal: true

module Staff
  # Move everything a DEACTIVATED staff member still looks after to one active
  # colleague, without retiring them. Deactivating keeps their customers,
  # leads, tickets and approvals where they are (an owner may want that for a
  # while); this is how the owner moves them on later. Same work list as
  # Staff::Retirement, all or nothing, one notification to whoever takes it.
  #
  #   Staff::Handover.new(user:, successor:, by:).call  # => { "customers" => 12, ... }
  class Handover
    class Error < StandardError; end

    def self.applies_to?(user)
      user.present? && !user.active? && Retirement.applies_to?(user.company)
    end

    # Deactivated, yet still holding work: what the user page and list flag.
    def self.pending?(user)
      applies_to?(user) && Retirement.handovers_for(user).any? { |handover| handover.count.positive? }
    end

    attr_reader :user, :successor, :by, :moved

    def initialize(user:, successor:, by:)
      @user = user
      @successor = successor
      @by = by
    end

    def call
      check!
      ActiveRecord::Base.transaction do
        user.lock!
        raise Error, I18n.t("staff.handover.errors.not_inactive") if user.active?

        @moved = Retirement.handovers_for(user, reason: :handover).to_h do |handover|
          [handover.key, handover.transfer!(to: successor, by: by)]
        end
      end
      notify_successor
      moved
    end

    private

    def check!
      raise Error, I18n.t("staff.retirement.errors.not_distribution") unless Retirement.applies_to?(user.company)
      raise Error, I18n.t("staff.handover.errors.not_inactive") if user.active?
      raise Error, I18n.t("staff.retirement.errors.successor_required") if successor.nil?
      raise Error, I18n.t("staff.retirement.errors.successor_self") if successor.id == user.id
      raise Error, I18n.t("staff.retirement.errors.successor_inactive") unless successor.active?
      raise Error, I18n.t("staff.retirement.errors.successor_inactive") unless successor.company_id == user.company_id
    end

    def notify_successor
      return if moved.values.sum.zero? || successor.id == by&.id

      Notification.deliver!(
        recipient: successor, company: user.company, notification_type: "sales",
        params: { message_key: "staff_work_moved_to_you",
                  message_params: { name: user.name, by: by&.name.to_s, handed_over: moved } }
      )
    end
  end
end
