# frozen_string_literal: true

module Customers
  # Removes a customer's row for good, with their addresses, timeline and
  # loyalty history. Only a customer already deleted (Customer#soft_delete), and
  # only one no sale or money document points at: those must keep their name.
  class DestroyPermanently
    Result = Struct.new(:errors) do
      def success? = errors.empty?
    end

    PARTY_MODELS = [Voucher, Expense, Income].freeze

    def self.call(customer)
      new(customer).call
    end

    def initialize(customer)
      @customer = customer
    end

    def call
      errors = []
      @customer.with_lock do
        errors = blockers
        next if errors.any? || @customer.destroy

        # Undo the dependents already removed before one refused: destroy's own
        # rollback is swallowed inside this outer transaction.
        errors = @customer.errors.full_messages.presence || [message(:in_use)]
        raise ActiveRecord::Rollback
      end
      Result.new(errors)
    rescue ActiveRecord::InvalidForeignKey
      Result.new([message(:in_use)])
    end

    private

    def blockers
      return [message(:not_deleted)] unless @customer.deleted?

      [
        (message(:orders) if Order.unscoped.exists?(customer_id: @customer.id)),
        (message(:money_documents) if money_documents?),
        (message(:merged) if Customer.including_merged.exists?(merged_into_id: @customer.id))
      ].compact
    end

    # party is polymorphic, so no foreign key protects these.
    def money_documents?
      PARTY_MODELS.any? { |model| model.unscoped.exists?(party_type: "Customer", party_id: @customer.id) }
    end

    def message(key) = I18n.t("customers.deletion.blocked.#{key}")
  end
end
