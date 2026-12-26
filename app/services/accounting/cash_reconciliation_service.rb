# frozen_string_literal: true

module Accounting
  class CashReconciliationService
    def initialize(session)
      @session = session
    end

    def compute_expected!
      expected = sales_summary.expected_cash_cents
      @session.update!(expected_cash_cents: expected)
      expected
    end

    def sales_summary
      @sales_summary ||= SessionSalesSummary.for_session(@session)
    end

    # Someone counting the cash itself, at the till or from the admin. Money already
    # refunded out of it for orders returned after the close is added back, so the
    # drawer is compared with what it held at its close and the refund is not read as
    # a shortage; the refund's voucher has already taken it out of the safe.
    def recount!(cash_in_hand_cents, by: nil)
      reconcile!(cash_in_hand_cents + sales_summary.returned_from_drawer_cents.to_i, by: by)
    end

    # `by` is whoever closed the drawer — the cashier at the till, or a manager
    # from the admin — and is recorded on the over/short documents.
    #
    # In the company's default (documented) mode the books take what the drawer
    # should have held (expected); the gap to the count becomes its own document
    # (Accounting::DrawerVarianceDocuments), so the safe still ends up holding
    # exactly what was counted. In simple mode the books take the count and the
    # gap is only reported.
    def reconcile!(counted_cents, by: nil)
      expected = @session.expected_cash_cents || compute_expected!
      variance = counted_cents - expected
      # A count correction keeps the mode the drawer was first closed under, so
      # changing the company setting never rewrites a closed drawer's books.
      documented = @session.status == "reconciled" ? @session.variance_documented? : Setting.document_drawer_variance?
      # Likewise a correction keeps when and by whom the drawer was first closed.
      first_close = @session.closed_at.nil?

      CashDrawerSession.transaction do
        @session.update!(
          counted_cash_cents: counted_cents,
          variance_cents: variance,
          variance_documented: documented,
          status: "reconciled",
          closed_at: first_close ? Time.current : @session.closed_at,
          closed_by_id: first_close ? (by || @session.user)&.id : @session.closed_by_id
        )

        ::Accounting::TreasuryLedgerService.sync_drawer_reconcile!(@session)
        ::Accounting::TreasuryLedgerService.sync_session_online_payments!(@session)
        # Last, so the drawer is banked only after the takings are in it.
        ::Accounting::TreasuryLedgerService.sync_drawer_deposit!(@session)
        ::Accounting::DrawerVarianceDocuments.sync!(@session, by: by)
      end

      AuditLogEntry.record!(
        action: "cash_drawer.reconciled",
        record: @session,
        # Whoever saved the count — the cashier, or a manager from admin.
        user: by || @session.user,
        changes_snapshot: {
          variance_cents: variance,
          counted: counted_cents,
          expected: expected,
          instapay_cents: sales_summary.instapay_cents,
          vodafone_cash_cents: sales_summary.vodafone_cash_cents
        }
      )

      notify_large_variance(variance, counted_cents, expected) if variance.abs > variance_alert_cents

      @session
    end

    # The branch's alert size. Closing never waits on it; owners, managers and accountants are
    # told afterwards and can review the drawer.
    def variance_alert_cents
      @session.location&.cash_variance_alert_cents || Location::DEFAULT_CASH_VARIANCE_ALERT_CENTS
    end

    private

    def notify_large_variance(variance, counted_cents, expected)
      NotifyService.deliver_to_managers(
        message_key: "cash_variance",
        message_params: {
          variance_kind: variance.positive? ? "over" : "short",
          cash_drawer_session_id: @session.id,
          variance_cents: variance.abs,
          counted_cents: counted_cents,
          expected_cents: expected,
          threshold_cents: variance_alert_cents,
          name: @session.user.name,
          branch: @session.location&.name.to_s,
          session_date: @session.session_date.iso8601
        }
      )
    end
  end
end
