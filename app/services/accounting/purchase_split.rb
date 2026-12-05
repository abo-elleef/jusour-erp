# frozen_string_literal: true

module Accounting
  # Splits a vendor document's total (invoice or credit note) between the
  # accounts its lines belong to: goods to Purchases 5100, each service item to
  # its own expense category. An invoice-level discount is shared across the
  # buckets in proportion to their line totals; the rounding remainder lands on
  # the largest bucket, so the parts always add up to the stored total and the
  # journal entry balances.
  #
  # Returns [[account, cents], ...] with zero buckets left out, goods first.
  class PurchaseSplit
    def self.call(lines, total_cents)
      new(lines, total_cents).call
    end

    def initialize(lines, total_cents)
      @lines = lines.reject { |line| line.respond_to?(:marked_for_destruction?) && line.marked_for_destruction? }
      @total = total_cents.to_i
    end

    def call
      return [] unless @total.positive?

      buckets = Hash.new(0)
      @lines.each { |line| buckets[account_for(line)] += line.line_total_cents.to_i }
      subtotal = buckets.values.sum
      # No line amounts to share by: the whole total is goods, as before.
      return [[SystemAccount::PURCHASES, @total]] if subtotal <= 0
      return [[buckets.keys.first, @total]] if buckets.size == 1

      shares = buckets.to_h { |account, cents| [account, (@total * cents.to_d / subtotal).floor] }
      largest = buckets.max_by { |_, cents| cents }.first
      shares[largest] += @total - shares.values.sum

      shares.reject { |_, cents| cents.zero? }
        .sort_by { |account, _| account == SystemAccount::PURCHASES ? 0 : 1 }
    end

    private

    def account_for(line)
      ingredient = line.ingredient
      ingredient&.service? && ingredient.expense_category ? ingredient.expense_category : SystemAccount::PURCHASES
    end
  end
end
