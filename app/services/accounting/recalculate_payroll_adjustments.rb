# frozen_string_literal: true

module Accounting
  # Brings day-based and overtime bonuses/penalties back in line with the staff
  # member's current daily/hourly rate.
  #
  # Those amounts are stored when recorded, while base pay is always read from
  # the current salary — so after a salary change (or a change to the company's
  # payroll day base) an open month mixed two salaries. Only months without a
  # PayrollSnapshot are touched: a finalized month was paid on what it shows.
  # Fixed amounts are left as typed.
  #
  #   Accounting::RecalculatePayrollAdjustments.call(users: [user])
  #   Accounting::RecalculatePayrollAdjustments.call(users: company.users, apply: false) # report only
  #
  # Returns one Change per adjustment whose amount differs.
  class RecalculatePayrollAdjustments
    Change = Struct.new(:adjustment, :user, :old_cents, :new_cents, keyword_init: true) do
      # Effect on the staff member's pay: a bigger penalty lowers it.
      def pay_delta_cents
        delta = new_cents - old_cents
        adjustment.penalty? ? -delta : delta
      end
    end

    def self.call(users:, apply: true)
      new(users: users, apply: apply).call
    end

    def initialize(users:, apply:)
      @users = Array(users)
      @apply = apply
    end

    def call
      @users.flat_map { |user| changes_for(user) }
    end

    private

    def changes_for(user)
      finalized = PayrollSnapshot.unscoped.where(user_id: user.id).pluck(:payroll_month).to_set
      changes = []

      PayrollAdjustment.unscoped
        .where(user_id: user.id)
        .where.not(unit_type: "fixed")
        .find_each do |adjustment|
          next if finalized.include?(adjustment.payroll_month)

          adjustment.user = user
          new_cents = adjustment.rate_based_amount_cents
          next if new_cents.nil? || new_cents == adjustment.amount_cents

          changes << Change.new(adjustment: adjustment, user: user,
                                old_cents: adjustment.amount_cents, new_cents: new_cents)
          # update_columns: the month is open (checked above) and nothing else
          # about the row changes, so validations have nothing to add.
          adjustment.update_columns(amount_cents: new_cents, updated_at: Time.current) if @apply
        end

      changes
    end
  end
end
