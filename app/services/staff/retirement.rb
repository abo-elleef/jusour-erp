# frozen_string_literal: true

module Staff
  # Retiring a staff member: deactivate them AND hand everything they still
  # look after to one successor, in a single transaction — either all of it
  # moves and they are retired, or nothing changes. Distribution companies
  # only (a rep's customers are the business); restaurants just deactivate.
  #
  #   Staff::Retirement.handovers_for(user)    # what would move (for the page)
  #   Staff::Retirement.new(user:, successor:, by:, retired_on:, note:).call
  #
  # What moves is the HANDOVERS list. Each entry is a Staff::Handovers::Base
  # subclass; adding a kind of work is adding a class here.
  class Retirement
    HANDOVERS = [
      Handovers::Customers,
      Handovers::OpenLeads,
      Handovers::ActiveTickets,
      Handovers::PaymentApprovals,
      Handovers::TicketCategories
    ].freeze

    class Error < StandardError; end

    def self.applies_to?(company)
      company.present? && company.distribution?
    end

    def self.handovers_for(user, reason: :retirement)
      HANDOVERS.map { |klass| klass.new(user, reason: reason) }
    end

    # Anything still assigned to them? Then a plain deactivate would strand it.
    def self.pending_handover?(user)
      applies_to?(user.company) && handovers_for(user).any? { |handover| handover.count.positive? }
    end

    attr_reader :user, :successor, :by, :retired_on, :note, :retirement

    def initialize(user:, successor:, by:, retired_on: nil, note: nil)
      @user = user
      @successor = successor
      @by = by
      @retired_on = retired_on.presence || Date.current
      @note = note.to_s.strip.presence
    end

    def call
      check!
      ActiveRecord::Base.transaction do
        user.lock!
        raise Error, I18n.t("staff.retirement.errors.not_active") unless user.active?

        moved = self.class.handovers_for(user).to_h do |handover|
          [handover.key, handover.transfer!(to: successor, by: by)]
        end
        user.update!(active: false, employment_end_on: retired_on)
        @retirement = StaffRetirement.create!(
          user: user, successor: successor, retired_by: by, retired_on: retired_on,
          note: note, handed_over: moved
        )
      end
      notify_successor
      retirement
    end

    private

    def check!
      raise Error, I18n.t("staff.retirement.errors.not_distribution") unless self.class.applies_to?(user.company)
      raise Error, I18n.t("staff.retirement.errors.not_active") unless user.active?
      raise Error, I18n.t("staff.retirement.errors.successor_required") if successor.nil?
      raise Error, I18n.t("staff.retirement.errors.successor_self") if successor.id == user.id
      raise Error, I18n.t("staff.retirement.errors.successor_inactive") unless successor.active?
      raise Error, I18n.t("staff.retirement.errors.successor_inactive") unless successor.company_id == user.company_id
    end

    # One notification for the whole handover. Not when the person retiring
    # someone hands the work to themselves. The counts are stored, not words,
    # so the message reads in the successor's own language
    # (ApplicationHelper#notification_message).
    def notify_successor
      return if retirement.handed_over_total.zero? || successor.id == by&.id

      Notification.deliver!(
        recipient: successor, company: user.company, notification_type: "sales",
        params: { message_key: "staff_handover_to_you",
                  message_params: { name: user.name, by: by&.name.to_s, handed_over: retirement.handed_over } }
      )
    end
  end
end
