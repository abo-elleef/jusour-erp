# frozen_string_literal: true

module Sales
  # Who has worked on which at-risk client (Customers > At risk). Nothing is
  # stored for it: a client is worked on once a contact (call / whatsapp /
  # email / meeting / note) is logged after their last purchase, so a client
  # who buys again starts clean the next time they turn at risk.
  #
  #   not_contacted — no contact and no decision since the last purchase;
  #   in_progress   — a contact since the last purchase, no decision;
  #   decided       — the newest decision since then is will order again / paused;
  #   lost          — the newest decision since then is lost.
  #
  # "Since the last purchase" = on a later calendar day (app time zone) than
  # the client's last realized invoice — a contact on the purchase day is the
  # sale itself. Lost clients leave the at-risk list for the Lost tab, which
  # also lists lost clients the at-risk rule no longer picks up.
  class AtRiskWork
    STATES = %w[not_contacted in_progress decided lost].freeze
    # The tabs: all = every at-risk client not lost.
    TABS = (%w[all] + STATES).freeze

    Work = Struct.new(:state, :last_contact, :decision, keyword_init: true)
    LostRow = Struct.new(:customer, :decision, :last_purchase_on, keyword_init: true)

    # { customer_id => Work } for the at-risk page's rows
    # (CustomerInsightsService::CustomerRow, with last_invoice_date).
    def self.for_rows(rows)
      return {} if rows.empty?

      since = rows.filter_map(&:last_invoice_date).min
      scope = CustomerActivity.where(customer_id: rows.map { |row| row.customer.id },
                                     activity_type: TimelineActivity::LOGGABLE_TYPES + [CustomerActivity::DECISION_TYPE])
      scope = scope.where(occurred_at: since.next_day.beginning_of_day..) if since
      by_customer = scope.includes(:user).recent.to_a.group_by(&:customer_id)

      rows.to_h do |row|
        after = (by_customer[row.customer.id] || []).select { |a| after_purchase?(a, row.last_invoice_date) }
        [row.customer.id, work_from(after)]
      end
    end

    # Newest-first activities since the last purchase → Work.
    def self.work_from(activities)
      decision = activities.find(&:decision?)
      contact = activities.find(&:loggable?)
      state = if decision then decision.lost? ? "lost" : "decided"
              elsif contact then "in_progress"
              else "not_contacted"
              end
      Work.new(state: state, last_contact: contact, decision: decision)
    end

    def self.after_purchase?(activity, last_purchase_on)
      last_purchase_on.nil? || activity.occurred_at.to_date > last_purchase_on
    end

    # Every lost client among `customers` (a Customer relation): their newest
    # decision is lost and newer than their last purchase. Newest decision first.
    def self.lost_rows(customers)
      latest = CustomerActivity.decisions.where(customer_id: customers.select(:id))
        .order(:customer_id, occurred_at: :desc, created_at: :desc)
        .select("DISTINCT ON (customer_activities.customer_id) customer_activities.id")
      decisions = CustomerActivity.where(id: latest).where(outcome: "lost").includes(:user).to_a
      return [] if decisions.empty?

      found = customers.where(id: decisions.map(&:customer_id)).includes(:assigned_user)
        .select("customers.*", "(#{Customer.last_invoice_date_sql}) AS last_purchase_on")
        .index_by(&:id)

      decisions.filter_map do |decision|
        customer = found[decision.customer_id]
        next unless customer && after_purchase?(decision, customer.last_purchase_on)

        LostRow.new(customer: customer, decision: decision, last_purchase_on: customer.last_purchase_on)
      end.sort_by { |row| [-row.decision.occurred_at.to_f, row.customer.name.to_s] }
    end

    # Whether one customer is lost right now (the customer page's badge): the
    # newest decision, if it is lost and newer than the last purchase.
    def self.lost_decision_for(customer)
      decision = customer.customer_activities.decisions.recent.first
      return unless decision&.lost?

      last = Customer.where(id: customer.id).pick(Arel.sql("(#{Customer.last_invoice_date_sql})"))
      decision if after_purchase?(decision, last)
    end
  end
end
