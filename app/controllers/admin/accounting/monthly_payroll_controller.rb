# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    class MonthlyPayrollController < BaseController
      include StaffLocationFilter
      include ExcelCsv

      def index
        @payroll_month = parse_payroll_month
        load_staff_location_filter
        @sort = parse_index_sort_param
        @sort_direction = parse_index_sort_direction_param
        @rows = sorted_payroll_rows
        @review_flags = ::Accounting::PayrollReviewFlags.for_rows(@rows, @payroll_month)
        @review_red_count = @review_flags.count { |_, flags| flags.any?(&:red?) }
        # The cards and bulk buttons always cover the whole month; only the
        # table narrows to the rows that need a look.
        @review_only = params[:review] == "1"
        @table_rows = @review_only ? @rows.select { |r| @review_flags.key?(r.user.id) } : @rows
        @finalized_count = @rows.count(&:finalized)
        @pending_count = @rows.count - @finalized_count
        # Record all leaves out red-flagged rows: each is checked and recorded
        # from its own row.
        @held_back_count = @rows.count { |r| !r.finalized && red_flagged?(r) }
        @recordable_count = @pending_count - @held_back_count
        # Recorded to pay later, and still owed something.
        @awaiting_payout_rows = @rows.select { |r| r.finalized && !r.snapshot.paid_out? && r.payout_cents.positive? }
        @treasuries = Treasury.active.payable.visible_to(current_user).ordered
        @default_treasury = Treasury.default_treasury
        @payout_vouchers = payout_vouchers_for(@rows)
        @printable_voucher_count = @payout_vouchers.values.count { |v| !v.voided? }

        respond_to do |format|
          format.html
          format.csv { send_excel_csv generate_csv, filename: export_filename }
        end
      end

      def finalize_all
        authorize PayrollSnapshot, :create?

        @payroll_month = parse_payroll_month
        load_staff_location_filter
        treasury = resolve_bulk_treasury
        paid_on = bulk_paid_on
        finalized = 0
        held_back = 0
        rows = payroll_staff_rows
        @review_flags = ::Accounting::PayrollReviewFlags.for_rows(rows, @payroll_month)

        rows.each do |row|
          next unless row.user.employed_in?(@payroll_month)
          next if row.finalized

          if red_flagged?(row)
            held_back += 1
            next
          end

          ::Accounting::FinalizePayrollService.new(
            row.user,
            @payroll_month,
            finalized_by: current_user,
            treasury: treasury,
            paid_on: paid_on
          ).call
          finalized += 1
        end

        notice = if finalized.positive?
                   t("flash.payroll_snapshot.bulk_recorded", count: finalized)
                 elsif held_back.zero?
                   t("flash.payroll_snapshot.all_recorded")
                 end
        held_note = t("flash.payroll_snapshot.bulk_held_back", count: held_back) if held_back.positive?
        redirect_to admin_accounting_monthly_payroll_path(payroll_index_params.merge(held_back.positive? ? { review: "1" } : {})),
          notice: [notice, held_note].compact.join(" ")
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_accounting_monthly_payroll_path(payroll_index_params),
          alert: e.record.errors.full_messages.to_sentence
      end

      # Pays out months recorded with "pay later": the figures were locked on
      # the month's last day, the money goes out now, dated the chosen day.
      # Everyone on the page still owed, or just one employee (user_id).
      # All or nothing, so a failure halfway doesn't leave half the staff paid.
      def pay_out
        authorize PayrollSnapshot, :create?

        @payroll_month = parse_payroll_month
        load_staff_location_filter
        treasury = resolve_bulk_treasury
        unless treasury
          return redirect_to admin_accounting_monthly_payroll_path(payroll_index_params),
            alert: t("flash.payroll_snapshot.pay_treasury_required")
        end

        snapshots = PayrollSnapshot.for_month(@payroll_month)
                                   .where(user: apply_staff_location_filter(User.all))
                                   .includes(:user)
        snapshots = snapshots.where(user_id: params[:user_id]) if params[:user_id].present?
        paid = 0

        ApplicationRecord.transaction do
          snapshots.each do |snapshot|
            voucher = ::Accounting::PayOutPayrollService.new(
              snapshot, treasury: treasury, paid_by: current_user, paid_on: bulk_paid_on
            ).call
            paid += 1 if voucher
          end
        end

        notice = paid.positive? ? t("flash.payroll_snapshot.bulk_paid", count: paid) : t("flash.payroll_snapshot.nothing_to_pay")
        redirect_to admin_accounting_monthly_payroll_path(payroll_index_params), notice: notice
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_accounting_monthly_payroll_path(payroll_index_params),
          alert: e.record.errors.full_messages.to_sentence
      end

      def export
        authorize :accounting, :export?
        @payroll_month = parse_payroll_month
        load_staff_location_filter
        @sort = parse_index_sort_param
        @sort_direction = parse_index_sort_direction_param
        @rows = sorted_payroll_rows
        send_excel_csv generate_csv, filename: export_filename
      end

      # Every salary payout voucher of the month (location filter applied), in
      # the table's order, one per printed sheet.
      def vouchers
        authorize Voucher, :index?
        @payroll_month = parse_payroll_month
        load_staff_location_filter
        @sort = parse_index_sort_param
        @sort_direction = parse_index_sort_direction_param
        rows = sorted_payroll_rows
        by_id = payout_vouchers_for(rows)
        @vouchers = rows.filter_map { |r| by_id[r.snapshot&.payout_voucher_id] }.reject(&:voided?)
        @total_cents = @vouchers.sum(&:amount_cents)
      end

      private

      # { voucher_id => Voucher } for the rows' payout vouchers, voided included.
      def payout_vouchers_for(rows)
        ids = rows.filter_map { |r| r.snapshot&.payout_voucher_id }
        return {} if ids.empty?

        Voucher.where(id: ids).includes(:treasury).index_by(&:id)
      end

      def red_flagged?(row)
        @review_flags.fetch(row.user.id, []).any?(&:red?)
      end

      def sorted_payroll_rows
        ::Accounting::MonthlyPayrollService.sort_rows(
          payroll_staff_rows,
          sort: @sort,
          direction: @sort_direction
        )
      end

      def payroll_staff_rows
        ::Accounting::MonthlyPayrollService.for_all_staff(
          @payroll_month,
          users: apply_staff_location_filter(::Accounting::MonthlyPayrollService.staff_scope(@payroll_month))
        )
      end

      def payroll_index_params
        {
          payroll_month: @payroll_month.strftime("%Y-%m"),
          location_id: @location_filter.presence
        }.compact
      end

      def export_filename
        parts = ["monthly-payroll", @payroll_month.strftime("%Y-%m")]
        if @company_wide_staff
          parts << "company-wide"
        elsif @location
          parts << location_filename_slug(@location)
        end
        "#{parts.join('-')}.csv"
      end

      def location_filename_slug(location)
        slug = location.slug.to_s.parameterize.presence
        slug ||= location.name.to_s.parameterize.presence
        slug.presence || location.id.to_s
      end

      def parse_index_sort_param
        sort = params[:sort].to_s
        ::Accounting::MonthlyPayrollService::INDEX_SORTABLE_COLUMNS.include?(sort) ? sort : ::Accounting::MonthlyPayrollService::INDEX_DEFAULT_SORT
      end

      def parse_index_sort_direction_param
        params[:direction].to_s == "desc" ? "desc" : ::Accounting::MonthlyPayrollService::INDEX_DEFAULT_SORT_DIRECTION
      end

      def resolve_bulk_treasury
        treasury_id = params.dig(:payroll_snapshot, :treasury_id)
        return if treasury_id.blank?

        Treasury.active.payable.visible_to(current_user).find(treasury_id)
      end

      def bulk_paid_on
        params.dig(:payroll_snapshot, :paid_on)
      end

      def generate_csv
        generate_excel_csv do |csv|
          csv << [
            t("accounting.shift_logs.employee"),
            t("accounting.monthly_payroll.base_salary"),
            t("accounting.monthly_payroll.attendance_pay"),
            t("accounting.monthly_payroll.daily_rate"),
            t("accounting.monthly_payroll.penalties"),
            t("accounting.monthly_payroll.bonuses"),
            t("accounting.monthly_payroll.net_pay"),
            t("accounting.monthly_payroll.paid_this_month"),
            t("accounting.monthly_payroll.payout_this_month")
          ]
          @rows.each do |row|
            csv << [
              row.user.name,
              amount(row.base_salary_cents),
              amount(row.attendance_pay_cents),
              amount(row.daily_rate_cents),
              amount(row.penalties_cents),
              amount(row.bonuses_cents),
              amount(row.net_pay_cents),
              amount(row.paid_cents),
              amount(row.payout_cents)
            ]
          end

          next if @rows.empty?

          csv << [
            t("accounting.monthly_payroll.totals"),
            amount(@rows.sum(&:base_salary_cents)),
            amount(@rows.sum(&:attendance_pay_cents)),
            "",
            amount(@rows.sum(&:penalties_cents)),
            amount(@rows.sum(&:bonuses_cents)),
            amount(@rows.sum(&:net_pay_cents)),
            amount(@rows.sum(&:paid_cents)),
            amount(@rows.sum(&:payout_cents))
          ]
        end
      end

      # Plain numeric amount for CSV — no currency symbol or thousands separators.
      def amount(cents)
        format("%.2f", cents.to_i / 100.0)
      end
    end
  end
end
