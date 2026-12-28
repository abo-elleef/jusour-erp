# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    class CashDrawerController < BaseController
      before_action :set_session, only: %i[show count reconcile payments attach_payments print_slip reopen
                                                 waive_shortage unwaive_shortage reassign_shortage]
      # Same rule as closing from the POS: no open, draft or unpaid order may be
      # left on the drawer. Admin used to skip it.
      before_action :block_open_orders!, only: :reconcile
      helper_method :print_mode?

      def index
        @locations = Location.active.branches.ordered
        # Blank means every branch — the whole business day in one view, which is
        # the question asked at day close. A branch is a narrowing, not the default.
        @location = @locations.find { |l| l.id == params[:location_id] }
        @date = params[:date]&.to_date || BusinessDay.today(location: @location)
        @drawer_treasuries = Treasury.active.cash_drawers.ordered
        # Filtering by drawer answers "what did this till do today" across the
        # cashiers who shared it, which is a different question from "what did this
        # branch do" and the one a manager asks when a till is short.
        @treasury = @drawer_treasuries.find { |t| t.id == params[:treasury_id] }
        @rows, @totals = ::Accounting::DrawerDayReport.call(
          date: @date, location: @location, treasury: @treasury
        )
        @sessions = @rows.map(&:session)

        respond_to do |format|
          format.html do
            render_day_receipt if params[:print] == "receipt"
          end
          format.csv do
            send_data "\uFEFF#{day_csv}", filename: "cash-drawer-#{@date}.csv", type: "text/csv; charset=utf-8"
          end
        end
      end

      # Read-only: what this drawer took, row by row, so its figures can be traced to
      # the orders behind them. Nothing here recomputes or saves anything.
      def show
        authorize @session, :show?
        calculator = ::Accounting::SessionSalesSummary.new(@session)
        @summary = calculator.call
        @payments = calculator.payments.to_a
        @invoices = calculator.invoices.to_a
        @invoice_payments = calculator.invoice_payments.to_a
        @attached = attach_history(@payments)
        @counted_in_totals = @payments.select { |p| ::Accounting::SessionSalesSummary::KEPT_STATUSES.include?(p.status) }
                                      .group_by(&:payment_method)
                                      .transform_values { |ps| ps.sum { |p| p.amount_cents - p.refunded_amount_cents } }
        @refunded_cents = @payments.sum(&:refunded_amount_cents)
        @shortage_reassignments = @session.shortage_reassignments.includes(:from_user, :to_user, :reassigned_by)
                                          .recent_first.to_a
        @reassign_candidates = reassign_candidates if policy(@session).reassign_shortage?
        @paid_outs = calculator.paid_outs.to_a
        @returns = calculator.returns
        @paid_out_categories = ::Accounting::DrawerPaidOuts.categories if policy(@session).manage_paid_outs?
      end

      def count
        service = ::Accounting::CashReconciliationService.new(@session)
        service.compute_expected!
        @sales_summary = service.sales_summary
        @blocking_orders = @session.open? ? @session.orders_blocking_close : []
      end

      def reconcile
        counted_cents = (params[:counted_cash].to_f * 100).to_i
        ::Accounting::CashReconciliationService.new(@session).recount!(counted_cents, by: current_user)
        # No register is known here, so it goes to the branch for whichever is open.
        Printing::PrintDrawerCloseService.call(session: @session.reload)
        redirect_to admin_accounting_cash_drawer_index_path,
              notice: t("flash.accounting.drawer_reconciled_to_treasury", treasury: @session.treasury.name)
      end

      # Reprint the closing slip. Printed at the branch (on an open register's
      # printer), not in the browser that asked.
      def print_slip
        authorize @session, :print_slip?
        Printing::PrintDrawerCloseService.call(session: @session)
        redirect_to admin_accounting_cash_drawer_path(@session), notice: t("flash.accounting.drawer_slip_queued")
      rescue Pundit::NotAuthorizedError
        redirect_to admin_accounting_cash_drawer_path(@session), alert: t("flash.accounting.drawer_slip_unavailable")
      end

      # Undo a close, same business day only. Owner / super manager, with a reason.
      # A manager takes a shortage off the cashier: the voucher to them is voided
      # and the same amount becomes a company expense, paid from the same safe —
      # the cash is still missing, so the safe must stay down by it.
      def waive_shortage
        return redirect_to_payroll_finalized if payroll_blocks_shortage_change?(:waive_shortage_available?)

        authorize @session, :waive_shortage?
        change_shortage_waiver!(waived: true)
        redirect_to admin_accounting_cash_drawer_path(@session), notice: t("flash.accounting.drawer_shortage_waived")
      rescue Pundit::NotAuthorizedError
        redirect_to admin_accounting_cash_drawer_path(@session), alert: t("flash.accounting.drawer_shortage_waive_failed")
      end

      def unwaive_shortage
        return redirect_to_payroll_finalized if payroll_blocks_shortage_change?(:unwaive_shortage_available?)

        authorize @session, :unwaive_shortage?
        change_shortage_waiver!(waived: false)
        redirect_to admin_accounting_cash_drawer_path(@session), notice: t("flash.accounting.drawer_shortage_unwaived")
      rescue Pundit::NotAuthorizedError
        redirect_to admin_accounting_cash_drawer_path(@session), alert: t("flash.accounting.drawer_shortage_waive_failed")
      end

      # The accountant moves the shortage to whoever really handled the cash:
      # the voucher is voided and re-issued to them, with a reason on record.
      def reassign_shortage
        authorize @session, :reassign_shortage?
        to_user = User.find_by(id: params[:to_user_id])
        result = ::Accounting::ReassignDrawerShortage.call(
          session: @session, to_user: to_user, by: current_user, reason: params[:reason]
        )
        if result.success?
          redirect_to admin_accounting_cash_drawer_path(@session),
                      notice: t("flash.accounting.drawer_shortage_reassigned", name: to_user.name)
        else
          redirect_to admin_accounting_cash_drawer_path(@session),
                      alert: t("flash.accounting.drawer_shortage_reassign_failed.#{result.error}")
        end
      rescue Pundit::NotAuthorizedError
        redirect_to admin_accounting_cash_drawer_path(@session), alert: t("flash.accounting.drawer_shortage_waive_failed")
      end

      def reopen
        authorize @session, :reopen?
        result = ::Accounting::ReopenCashDrawer.call(
          session: @session, user: current_user, reason: params[:reason]
        )

        if result.success?
          redirect_to admin_accounting_cash_drawer_path(@session), notice: t("flash.accounting.drawer_reopened")
        else
          redirect_to admin_accounting_cash_drawer_path(@session),
                      alert: t("flash.accounting.drawer_reopen_#{result.error}")
        end
      rescue Pundit::NotAuthorizedError
        redirect_to admin_accounting_cash_drawer_path(@session), alert: t("flash.accounting.drawer_reopen_forbidden")
      end

      # Payments taken before this drawer was opened (so they belong to no drawer),
      # for an admin to pull into it.
      def payments
        @attacher = ::Accounting::DrawerPaymentAttacher.new(@session)
        @payments = @attacher.candidates
      end

      def attach_payments
        result = ::Accounting::DrawerPaymentAttacher.attach!(
          session: @session, payment_ids: params[:payment_ids], by: current_user
        )

        if result.ok?
          redirect_to payments_admin_accounting_cash_drawer_path(@session),
                      notice: t("flash.accounting.drawer_payments_attached", count: result.attached.size)
        else
          redirect_to payments_admin_accounting_cash_drawer_path(@session),
                      alert: t("flash.accounting.drawer_attach_#{result.error}")
        end
      end

      private

      # ?print=1 opens a clean copy (no filters, forms or row actions) and the
      # print dialog, like the ledger reports.
      def print_mode?
        params[:print].present?
      end

      # ?print=receipt: the day's totals on 80mm receipt paper, printed from the
      # browser. Same rows and totals as the page, so it follows the branch / drawer
      # filters. Only for a finished day: a total with a drawer still open would be
      # read as final when it is not.
      def render_day_receipt
        unless @totals.fully_closed?
          return redirect_to admin_accounting_cash_drawer_index_path(request.query_parameters.except("print")),
                             alert: t("accounting.cash_drawer.print_receipt_closed_only")
        end

        render :receipt, layout: "print_receipt"
      end

      # The same rows and totals the table shows, so it follows the same filters.
      def day_csv
        CSV.generate do |csv|
          csv << [t("accounting.cash_drawer.title"), @date.to_s,
                  @location&.name || t("accounting.cash_drawer.all_locations"),
                  @treasury&.name || t("accounting.cash_drawer.all_drawers")]
          csv << [t("admin.locations.type_branch"), t("accounting.cash_drawer.cashier"), t("accounting.shared.treasury"),
                  t("accounting.cash_drawer.opened_at"), t("accounting.cash_drawer.status"),
                  t("payment.methods.cash"), t("payment.methods.instapay"), t("payment.methods.vodafone_cash"),
                  t("accounting.cash_drawer.expected"), t("accounting.cash_drawer.counted"),
                  t("accounting.cash_drawer.variance"), t("accounting.cash_drawer.banked_to"),
                  t("accounting.cash_drawer.banked")]
          @rows.each do |row|
            session = row.session
            csv << [session.location&.name, session.user.name, session.treasury.name,
                    I18n.l(session.created_at, format: :short_time), helpers.accounting_drawer_status(session.status),
                    csv_amount(row.cash_cents), csv_amount(row.instapay_cents), csv_amount(row.vodafone_cash_cents),
                    csv_amount(session.expected_cash_cents), csv_amount(session.counted_cash_cents),
                    csv_amount(session.variance_cents),
                    (row.deposit_treasury.name if row.deposit_treasury && row.deposited_cents.positive?),
                    csv_amount(row.deposited_cents)]
          end
          csv << [t("accounting.cash_drawer.table_total"), nil, nil, nil, nil,
                  csv_amount(@totals.cash_cents), csv_amount(@totals.instapay_cents),
                  csv_amount(@totals.vodafone_cash_cents), csv_amount(@totals.expected_cents),
                  csv_amount(@totals.counted_cents), csv_amount(@totals.variance_cents), nil,
                  csv_amount(@totals.deposited_cents)]
          csv << []
          csv << [t("accounting.cash_drawer.total_sales"), csv_amount(@totals.total_sales_cents)]
          csv << [t("accounting.cash_drawer.driver_payouts"), csv_amount(-@totals.driver_payout_cents)]
          # Only on a day that had any, like the page and the receipt.
          csv << [t("accounting.cash_drawer.paid_outs.title"), csv_amount(-@totals.paid_out_cents)] if @totals.paid_out_cents.positive?
          csv << [t("accounting.cash_drawer.net_takings"), csv_amount(@totals.net_takings_cents)]
          csv << [t("accounting.cash_drawer.actual_takings"), csv_amount(@totals.actual_takings_cents)]
          if @totals.returned_cents.positive?
            csv << [t("accounting.cash_drawer.returns.title"), csv_amount(-@totals.returned_cents)]
            csv << [t("accounting.cash_drawer.returns.after"), csv_amount(@totals.after_returns_cents)]
          end
        end
      end

      # Blank, not 0.00, for a drawer nobody has counted yet — same as the em dash on screen.
      def csv_amount(cents)
        cents.nil? ? nil : format("%.2f", cents.to_d / 100)
      end

      # payment id => the audit entry that moved it into this drawer, if one did.
      def attach_history(payments)
        entries = AuditLogEntry.includes(:user)
                               .where(action: "payment.attached_to_drawer", record_type: "Payment",
                                      record_id: payments.map(&:id))
                               .order(:created_at)
        entries.select { |e| e.changes_snapshot["cash_drawer_session_id"] == @session.id }
               .index_by(&:record_id)
      end

      # Allowed in every other way, but the month's payroll already netted it.
      def payroll_blocks_shortage_change?(available_rule)
        policy(@session).public_send(available_rule) && @session.shortage_payroll_finalized?
      end

      def redirect_to_payroll_finalized
        redirect_to admin_accounting_cash_drawer_path(@session),
                    alert: t("flash.accounting.drawer_shortage_payroll_finalized", name: @session.shortage_bearer.name)
      end

      def change_shortage_waiver!(waived:)
        CashDrawerSession.transaction do
          @session.update_columns(
            shortage_waived_at: (Time.current if waived),
            shortage_waived_by_id: (current_user.id if waived)
          )
          ::Accounting::DrawerVarianceDocuments.sync!(@session, by: current_user)
          AuditLogEntry.record!(
            action: waived ? "cash_drawer.shortage_waived" : "cash_drawer.shortage_unwaived",
            record: @session,
            user: current_user,
            changes_snapshot: { variance_cents: @session.variance_cents }
          )
        end
      end

      # Staff who could have worked this branch: everyone active with access to it,
      # minus whoever carries the shortage now.
      def reassign_candidates
        User.active
            .left_joins(:user_locations)
            .where(all_locations: true).or(User.active.left_joins(:user_locations)
                                               .where(user_locations: { location_id: @session.location_id }))
            .where.not(id: @session.shortage_bearer.id)
            .distinct.order(:name)
      end

      def block_open_orders!
        return unless @session.open?

        count = @session.orders_blocking_close.size
        return if count.zero?

        redirect_to count_admin_accounting_cash_drawer_path(@session),
                    alert: t("flash.accounting.drawer_has_open_orders", count: count)
      end

      def set_session
        @session = CashDrawerSession.find(params[:id])
      end
    end
  end
end
