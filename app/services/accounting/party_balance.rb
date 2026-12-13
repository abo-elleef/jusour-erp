# frozen_string_literal: true

module Accounting
  # Where a party stands with the company, for the party picker: positive when
  # the party owes us (عليه), negative when we owe the party (له). Each type
  # keeps its balance on its own side, so this turns them all to ours.
  module PartyBalance
    module_function

    # selection: "Customer:<id>", as the picker's hidden field carries it.
    # nil when it names nothing we know.
    def for_selection(selection)
      type, id = selection.to_s.split(":", 2)
      return unless Partyable::PARTY_TYPES.include?(type) && id.present?

      record = type.constantize.find_by(id: id)
      record && owed_to_us_cents(record)
    end

    def owed_to_us_cents(record)
      case record
      when Customer        then record.ar_balance_cents          # AR: + they owe us
      when ShippingCompany then record.balance_cents             # AR: + they owe us
      when Supplier        then -record.ap_balance_cents         # AP: + we owe them
      when Partner         then -record.balance_cents            # current account: + we owe them
      when Loan            then -record.outstanding_balance_cents # + we owe the lender
      when User            then -record.staff_balance_cents      # + we owe the employee
      end
    end
  end
end
