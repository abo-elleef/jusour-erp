# frozen_string_literal: true

module Customers
  # Merging duplicate customers into one, like retiring a staff member: the
  # survivor takes over everything the duplicates hold, and each duplicate is
  # kept, marked merged (merged_into), and drops out of every list, picker and
  # follow-up. All of it in one transaction — either everything moves or
  # nothing changes.
  #
  #   Customers::Merge.new(survivor:, duplicates: [a, b], by: user).call
  #
  # What moves to the survivor: invoices, credit notes, tickets, POS orders,
  # loyalty transactions, timeline entries, addresses, leads, online/storefront
  # requests, vouchers/expenses/incomes that name the customer as party, and
  # the AR ledger treasury (only when the survivor has none — two AR accounts
  # would need an accounting decision, so that case is refused).
  #
  # The survivor's own details win; a blank one is filled from a duplicate
  # (phones, email, notes, credit terms, price tier). total_spent and loyalty
  # points add up. The salesperson is the one on the customer with the latest
  # invoice (Bazzar rule: a customer belongs to the rep of their last sale),
  # and the follow-up date comes with them.
  class Merge
    class Error < StandardError; end

    # [model, column] pairs moved with update_all.
    DIRECT_LINKS = [
      [CustomerInvoice, :customer_id], [CreditNote, :customer_id], [Ticket, :customer_id],
      [Order, :customer_id], [LoyaltyTransaction, :customer_id], [CustomerActivity, :customer_id],
      [Lead, :customer_id], [OnlineOrderRequest, :customer_id], [StorefrontOrderRequest, :customer_id],
      [CustomerDevice, :customer_id]
    ].freeze
    PARTY_MODELS = [Voucher, Expense, Income].freeze
    FILL_IF_BLANK = %i[notes standing_note price_tier_id discount_override_percent credit_warning_limit_cents
                       credit_hard_limit_cents credit_terms_days originating_lead_id].freeze

    attr_reader :survivor, :duplicates, :by, :moved

    def initialize(survivor:, duplicates:, by:)
      @survivor = survivor
      @duplicates = Array(duplicates).uniq.reject { |dup| dup.id == survivor.id }
      @by = by
      @moved = {}
    end

    def call
      ActiveRecord::Base.transaction do
        lock_all!
        check!
        # Read before absorbing: a duplicate's rep and date are cleared as it merges.
        owner = latest_buyer
        rep_id = owner.assigned_user_id
        # Their date, or the soonest one any of the records had.
        follow_up = owner.next_follow_up_at || [survivor, *duplicates].filter_map(&:next_follow_up_at).min
        duplicates.each { |dup| absorb(dup) }
        if rep_id
          survivor.assigned_user_id = rep_id
          survivor.next_follow_up_at = follow_up
        end
        survivor.save!(validate: false)
      end
      survivor
    end

    # Why these customers cannot be merged, in words, or nil when they can.
    def refusal
      return refusal_text(:nothing) if duplicates.empty?

      everyone = [survivor, *duplicates]
      return refusal_text(:companies) if everyone.map(&:company_id).uniq.size > 1

      merged = everyone.find(&:merged?)
      return refusal_text(:already_merged, name: merged.display_name) if merged

      refusal_text(:two_accounts) if everyone.count { |customer| customer.treasury_id.present? } > 1
    end

    # The salesperson the merged customer ends up with.
    def resulting_salesperson
      latest_buyer.assigned_user || survivor.assigned_user
    end

    # Numbers and email the merged customer has no room for. They are written
    # in the timeline note, since the duplicate gives up its own.
    def contacts_left_over
      phones = [survivor, *duplicates].flat_map(&:contact_phones).uniq
      emails = [survivor, *duplicates].filter_map { |customer| customer.email.presence }.uniq
      phones.drop(2) + emails.drop(1)
    end

    private

    def refusal_text(key, **args)
      I18n.t("customers.merge.refused.#{key}", **args)
    end

    def lock_all!
      survivor.lock!
      duplicates.each(&:lock!)
    end

    def check!
      reason = refusal
      raise Error, reason if reason
    end

    # The customer whose last realized invoice is the latest; the survivor on a tie
    # or when nobody bought.
    def latest_buyer
      last = CustomerInvoice.unscoped.realized.where(customer_id: [survivor.id, *duplicates.map(&:id)])
                            .group(:customer_id).maximum(:invoice_date)
      [survivor, *duplicates].max_by { |customer| [last[customer.id] || Date.new(1900), customer == survivor ? 1 : 0] }
    end

    def absorb(dup)
      counts = move_links(dup)
      left_over = take_phones(dup)
      take_details(dup)
      move_addresses(dup)
      move_treasury(dup)

      survivor.total_spent_cents += dup.total_spent_cents.to_i
      survivor.loyalty_points += dup.loyalty_points.to_i
      survivor.customer_type = "commercial" if dup.customer_type == "commercial"

      dup.update_columns(merged_into_id: survivor.id, merged_at: Time.current, merged_by_id: by&.id,
                         assigned_user_id: nil, next_follow_up_at: nil, updated_at: Time.current)
      survivor.customer_activities.create!(
        user: by, activity_type: "customer_merge", occurred_at: Time.current,
        note: timeline_note(dup, counts, left_over)
      )
      moved[dup.id] = counts
    end

    def timeline_note(dup, counts, left_over)
      note = I18n.t("customers.merge.timeline_note", name: dup.name.to_s, code: dup.legacy_code.presence || "—",
                    invoices: counts[CustomerInvoice.name], credit_notes: counts[CreditNote.name])
      return note if left_over.empty?

      "#{note} #{I18n.t("customers.merge.left_over_note", contacts: left_over.join(", "))}"
    end

    def move_links(dup)
      counts = DIRECT_LINKS.to_h do |model, column|
        [model.name, model.unscoped.where(column => dup.id).update_all(column => survivor.id)]
      end
      PARTY_MODELS.each do |model|
        counts[model.name] = model.unscoped.where(party_type: "Customer", party_id: dup.id)
                                  .update_all(party_id: survivor.id)
      end
      counts
    end

    # Phones and email move only into empty slots and never twice. The
    # duplicate lets go first: the unique indexes would refuse two holders.
    # Returns what found no room.
    def take_phones(dup)
      held = [survivor.phone, survivor.phone_secondary].compact_blank
      offered = [dup.phone, dup.phone_secondary].compact_blank - held
      email = dup.email
      dup.update_columns(phone: nil, phone_secondary: nil, email: nil)
      survivor.email = email if survivor.email.blank? && email.present?
      left_over = offered.reject do |phone|
        if survivor.phone.blank? then survivor.phone = phone
        elsif survivor.phone_secondary.blank? then survivor.phone_secondary = phone
        end
      end
      left_over << email if email.present? && email != survivor.email
      left_over
    end

    def take_details(dup)
      FILL_IF_BLANK.each do |attr|
        survivor[attr] = dup[attr] if survivor[attr].blank? && dup[attr].present?
      end
    end

    def move_addresses(dup)
      have = survivor.addresses.reload.map { |address| address.address.to_s.squish }
      CustomerAddress.where(customer_id: dup.id).find_each do |address|
        if have.include?(address.address.to_s.squish)
          address.destroy!
        else
          address.update_columns(customer_id: survivor.id, is_default: false)
          have << address.address.to_s.squish
        end
      end
    end

    def move_treasury(dup)
      return if dup.treasury_id.blank?

      Treasury.unscoped.where(id: dup.treasury_id).update_all(customer_id: survivor.id)
      survivor.treasury_id = dup.treasury_id
      dup.update_columns(treasury_id: nil)
    end
  end
end
