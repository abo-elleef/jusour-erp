# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # سند قبض / سند صرف — the document for money crossing a treasury.
    #
    # A voucher records that money moved on a given day; if the amount, the date
    # or the treasury is wrong the document is voided, which takes the cash back,
    # and a new one is issued with its own number. Only a voucher for a category
    # has an edit, for its category, branch and notes: no money moves there.
    class VouchersController < BaseController
      include PrintableDocument

      # `settles` value for "spread across the party's open invoices".
      OLDEST_FIRST = "oldest_first"

      # What the voucher is for. The form asks, with nothing picked beforehand:
      # money left "on account" by default never reached the profit.
      KINDS = %w[category document account].freeze

      before_action :set_voucher, only: %i[show print edit update destroy]

      def index
        parse_date_range(default_start: Date.current.beginning_of_month)

        @q = Voucher.ransack(params[:q])
        scope = @q.result.includes(:treasury, :user, :expense_category, :income_category, :location,
                                   payment_allocations: :settles)
        scope = scope.on_date_range(@start_date, @end_date)
        scope = scope.where(direction: params[:direction]) if Voucher::DIRECTIONS.include?(params[:direction])
        scope = scope.where(treasury_id: params[:treasury_id]) if params[:treasury_id].present?
        scope = scope.for_location(params[:location_id]) if params[:location_id].present?
        @search = params[:search].to_s.strip
        scope = scope.search_text(@search) if @search.present?

        totals = scope.unscope(:includes).active
        @received_cents = totals.receipts.sum(:amount_cents)
        @paid_cents     = totals.payments.sum(:amount_cents)

        ordered = scope.order(voucher_date: :desc, created_at: :desc)

        if request.format.csv?
          return send_data vouchers_csv(ordered),
                           filename: "vouchers-#{@start_date}-#{@end_date}.csv",
                           type: "text/csv; charset=utf-8"
        end

        @pagy, @vouchers = pagy(:offset, ordered, limit: 50)
        @treasuries = Treasury.active.visible_to(current_user).ordered
      end

      # Server search behind the party picker's customer box, on the voucher,
      # expense and income forms (all three need accounting:transactions).
      def party_search
        render json: ::Accounting::PartyOptions.search_customers(params[:q])
      end

      # The picked party's balance, shown under the party picker.
      def party_balance
        cents = ::Accounting::PartyBalance.for_selection(params[:party])
        return head(:not_found) if cents.nil?

        key = if cents.positive? then "owes_us" elsif cents.negative? then "we_owe" else "settled" end
        render json: { text: t("accounting.shared.party_balance.#{key}", amount: helpers.format_amount(cents.abs)),
                       side: key }
      end

      def show
        authorize @voucher
        @journal_entry = JournalEntry.for_source(@voucher).includes(:lines).first
        @allocations = @voucher.payment_allocations.includes(:settles).order(:created_at)
        @audits = @voucher.audits.includes(:user).reorder(version: :desc) if @voucher.direct?
      end

      # The voucher on paper, 80 mm or A4 (?size=). Never the party's balance:
      # that is shown on the form only.
      def print
        authorize @voucher, :show?
        @allocations = @voucher.payment_allocations.includes(:settles).order(:created_at)
        render_print_document
      end

      def new
        @voucher = Voucher.new(voucher_date: carried_date || Date.current,
                               direction: requested_direction,
                               treasury: carried_treasury || Treasury.default_treasury,
                               party_selection: params[:party])
        authorize @voucher
        @kind = requested_kind
        prefill_from_invoice
        prefill_from_record
        prefill_from_party
        load_form_collections
      end

      def create
        @voucher = Voucher.new(voucher_params)
        authorize @voucher
        @kind = requested_kind
        check_kind!

        if (@over_cap = staff_payment_over_cap) || (@over_owed = supplier_payment_over_owed)
          load_form_collections
          return render :new, status: :unprocessable_entity
        end

        allocations = requested_allocations
        validate_invoice_allocations!(allocations)
        validate_record_allocations!(allocations)
        if unconfirmed_voided_record?(allocations)
          @voucher.errors.add(:base, t("accounting.vouchers.voided_record.unconfirmed"))
          load_form_collections
          return render :new, status: :unprocessable_entity
        end
        # Saved on its own, before the voucher exists: the record's after-commit
        # sync would otherwise take the new voucher for the one that paid it from
        # the old treasury, and void it.
        allocations.each { |a| a[:settles].put_back_on_account! if a[:settles].try(:stranded?) }

        result = ::Accounting::RecordVoucherService.new(
          direction:    voucher_params[:direction],
          treasury:     Treasury.find_by(id: voucher_params[:treasury_id]),
          user:         current_user,
          amount_cents: @voucher.amount_cents,
          voucher_date: voucher_params[:voucher_date].presence || Date.current,
          counterparty: voucher_params[:counterparty],
          notes:        voucher_params[:notes],
          allocations:  allocations,
          party_type:   @voucher.party_type,
          party_id:     @voucher.party_id,
          category:     @voucher.category,
          location_id:  @voucher.location_id
        ).call
        receipt = params.dig(:voucher, :receipt_image)
        result.receipt_image.attach(receipt) if receipt.present?

        redirect_to after_create_path(result), notice: t("flash.accounting.voucher_recorded", number: result.number)
      rescue ::Accounting::RecordVoucherService::Error, ActiveRecord::RecordInvalid => e
        @voucher.errors.add(:base, e.message)
        load_form_collections
        render :new, status: :unprocessable_entity
      end

      def edit
        authorize @voucher
        load_categories
      end

      def update
        authorize @voucher
        @voucher.correct!(category: picked_category, location_id: voucher_params[:location_id],
                          notes: voucher_params[:notes])
        redirect_to admin_accounting_voucher_path(@voucher),
                    notice: t("flash.accounting.voucher_corrected", number: @voucher.number)
      rescue ActiveRecord::RecordInvalid
        load_categories
        render :edit, status: :unprocessable_entity
      end

      # Voiding gives the money back and removes the entry, the same way deleting
      # an expense does. A backfilled voucher posted nothing and describes cash
      # that moved before vouchers existed, so voiding one would misrepresent
      # history rather than correct it — the policy refuses those.
      def destroy
        authorize @voucher

        snapshot = {
          number:       @voucher.number,
          direction:    @voucher.direction,
          amount_cents: @voucher.amount_cents,
          date:         @voucher.voucher_date,
          treasury:     @voucher.treasury&.name,
          settles:      @voucher.payment_allocations.map { |a| helpers.settled_label(a.settles) }.compact
        }

        @voucher.void_by_hand!(user: current_user)
        AuditLogEntry.record!(action: "voucher.destroy", record: @voucher, user: current_user,
                              changes_snapshot: snapshot)

        redirect_to admin_accounting_vouchers_path, notice: t("flash.accounting.voucher_voided")
      end

      private

      def set_voucher
        @voucher = Voucher.find(params[:id])
      end

      # A warning, not a rule: paying an employee more than they're owed plus
      # a month's salary is sometimes exactly what the owner means to do. The
      # form comes back once with the figures; ticking the confirmation and
      # submitting again goes through.
      def staff_payment_over_cap
        return unless @voucher.payment? && @voucher.party.is_a?(::User)
        return if params[:confirm_over_cap] == "1"

        employee = @voucher.party
        headroom = employee.staff_payment_headroom_cents
        return if @voucher.amount_cents.to_i <= headroom

        { employee: employee,
          owed_cents: employee.staff_balance_cents,
          salary_cents: employee.monthly_salary_cents.to_i,
          excess_cents: @voucher.amount_cents.to_i - headroom }
      end

      # The same kind of warning for a supplier: paying ahead is allowed, but
      # only once the amount above what we owe them has been seen.
      def supplier_payment_over_owed
        return unless @kind == "account" && @voucher.payment? && @voucher.party.is_a?(::Supplier)
        return if params[:confirm_over_cap] == "1"

        owed = [@voucher.party.ap_balance_cents, 0].max
        excess = @voucher.amount_cents.to_i - owed
        { supplier: @voucher.party, owed_cents: owed, excess_cents: excess } if excess.positive?
      end

      # `direction` comes as a query param on new, and inside the form on a
      # failed create that re-renders it.
      def requested_direction
        direction = params[:direction].presence || params.dig(:voucher, :direction)
        Voucher::DIRECTIONS.include?(direction) ? direction : Voucher::PAYMENT
      end

      # Asked on the form; links that open it already say what they are paying.
      def requested_kind
        return params[:voucher_for] if KINDS.include?(params[:voucher_for])
        return "document" if params[:settles].present?

        "account" if @voucher.party.present?
      end

      # Each kind keeps only what belongs to it, so a field filled in before the
      # choice was changed can never be saved with the voucher.
      def check_kind!
        @voucher.location_id = nil unless @kind == "category"
        case @kind
        when "category"
          @voucher.party = nil
          @voucher.category = picked_category
          kind_error!("pick_category") if @voucher.category.nil?
        when "document"
          kind_error!("pick_document") if params[:settles] != OLDEST_FIRST && find_settles_target.nil?
        when "account"
          kind_error!("pick_party") if @voucher.party.nil?
        else
          kind_error!("pick_kind")
        end
      end

      def kind_error!(key)
        raise ::Accounting::RecordVoucherService::Error, t("accounting.vouchers.errors.#{key}")
      end

      def picked_category
        categories.find_by(id: params.dig(:voucher, :category_id).presence)
      end

      # Never a system category: those are written by their own documents.
      def categories
        (@voucher.receipt? ? IncomeCategory : ExpenseCategory).manual.ordered
      end

      def load_categories
        @categories = categories.to_a
      end

      # "Issue and add another" keeps the day, the treasury and the kind: a day's
      # small expenses are entered in one go.
      def after_create_path(voucher)
        return admin_accounting_voucher_path(voucher) if params[:add_another].blank?

        new_admin_accounting_voucher_path(direction: voucher.direction, voucher_for: @kind,
                                          voucher_date: voucher.voucher_date, treasury_id: voucher.treasury_id)
      end

      def carried_date
        Date.iso8601(params[:voucher_date].to_s)
      rescue Date::Error
        nil
      end

      def carried_treasury
        return if params[:treasury_id].blank?

        Treasury.active.payable.visible_to(current_user).find_by(id: params[:treasury_id])
      end

      # What the voucher settles. One target for now — the table takes many, and
      # will when vouchers absorb supplier and customer payments.
      def requested_allocations
        return [] unless @kind == "document"
        return oldest_first_allocations if params[:settles] == OLDEST_FIRST

        settles = find_settles_target
        return [] if settles.nil?

        amount = params[:allocation_amount_pounds].presence
        cents  = amount ? (amount.to_d * 100).round : @voucher.amount_cents
        return [] if cents <= 0

        [{ settles: settles, amount_cents: cents }]
      end

      def find_settles_target
        type, id = params[:settles].to_s.split(":", 2)
        return nil if id.blank?

        case type
        when "Expense"         then Expense.find_by(id: id)
        when "Income"          then Income.find_by(id: id)
        when "CustomerInvoice" then CustomerInvoice.find_by(id: id)
        end
      end

      # One amount spread across the customer's open invoices, oldest first, as a
      # single voucher. A customer may pay ahead: anything left over is allocated
      # to the customer, on their own receivable. A supplier has no such option to
      # pick: every payment to their account is matched that way by itself (see
      # Accounting::MatchSupplierPaymentsService).
      def oldest_first_allocations
        party = @voucher.party
        unless party.is_a?(::Customer) && voucher_params[:direction] == Voucher::RECEIPT
          raise ::Accounting::RecordVoucherService::Error, t("accounting.vouchers.errors.oldest_first_needs_party")
        end

        remaining = @voucher.amount_cents.to_i
        allocations = open_customer_invoices(party).each_with_object([]) do |invoice, list|
          break list if remaining <= 0

          applied = [remaining, invoice.balance_due_cents].min
          remaining -= applied
          list << { settles: invoice, amount_cents: applied }
        end
        allocations << { settles: party, amount_cents: remaining } if remaining.positive?
        allocations
      end

      def open_customer_invoices(customer)
        customer.customer_invoices.outstanding.on_account.order(:invoice_date, :created_at)
                .select { |invoice| invoice.balance_due_cents.positive? }
      end

      # The supplier and supplier invoice pages link in with `party=Supplier:<id>`,
      # the customer statement with `party=Customer:<id>&settles=oldest_first`.
      def prefill_from_party
        party = @voucher.party
        if party.is_a?(::Supplier) && @voucher.payment? && params[:settles].blank?
          @voucher.amount_cents = [party.ap_balance_cents, 0].max
          @voucher.counterparty = party.name
        elsif party.is_a?(::Customer) && params[:settles] == OLDEST_FIRST
          @selected_settles = OLDEST_FIRST
          @voucher.amount_cents = open_customer_invoices(party).sum(&:balance_due_cents)
          @voucher.counterparty = party.display_name
        end
      end

      # Customer invoices are collected from here and nowhere else, so the invoice
      # page links in with `settles=CustomerInvoice:<id>`. Start the voucher off
      # with what's left on it and the customer it's owed by.
      def prefill_from_invoice
        invoice = find_settles_target
        return unless invoice.is_a?(::CustomerInvoice)

        @selected_settles = params[:settles]
        @voucher.amount_cents = [invoice.balance_due_cents, 0].max
        @voucher.party_type = "Customer"
        @voucher.party_id = invoice.customer_id
        @voucher.counterparty = invoice.customer.display_name
      end

      # The Pay link on the expenses and incomes lists: what is left on the record.
      def prefill_from_record
        record = find_settles_target
        return unless record.is_a?(::VoucherSettleable) && record.outstanding_cents.positive?

        @selected_settles = params[:settles]
        @voucher.amount_cents = record.outstanding_cents
        @voucher.notes = record.description
      end

      # Its last voucher was voided, so it may be a mistake or a duplicate that
      # was never deleted. The confirmation names the record: changing what the
      # voucher pays asks again.
      def unconfirmed_voided_record?(allocations)
        allocations.any? do |allocation|
          record = allocation[:settles]
          record.is_a?(::VoucherSettleable) && params[:confirm_voided] != record.id && record.voided_voucher?
        end
      end

      # A page left open must not pay the same expense twice, nor a payment
      # collect an income.
      def validate_record_allocations!(allocations)
        allocations.each do |allocation|
          record = allocation[:settles]
          next unless record.is_a?(::VoucherSettleable)

          expected = record.is_a?(::Expense) ? Voucher::PAYMENT : Voucher::RECEIPT
          kind_error!("pick_document") if voucher_params[:direction] != expected
          next if allocation[:amount_cents] <= record.outstanding_cents

          raise ::Accounting::RecordVoucherService::Error,
                t("accounting.vouchers.errors.exceeds_record_balance",
                  amount: helpers.format_amount([record.outstanding_cents, 0].max))
        end
      end

      # RecordVoucherService trusts what it settles; an invoice has a balance and a
      # direction of its own, so check them here before any money moves.
      def validate_invoice_allocations!(allocations)
        allocations.each do |allocation|
          invoice = allocation[:settles]
          next unless invoice.is_a?(::CustomerInvoice)

          if voucher_params[:direction] != Voucher::RECEIPT || !payable_customer_invoice?(invoice)
            raise ::Accounting::RecordVoucherService::Error, t("accounting.vouchers.errors.invoice_not_payable")
          end
          if allocation[:amount_cents] > invoice.balance_due_cents
            raise ::Accounting::RecordVoucherService::Error, t("accounting.vouchers.errors.exceeds_invoice_balance",
                                                               amount: helpers.format_amount(invoice.balance_due_cents))
          end
          if @voucher.party.present? && @voucher.party != invoice.customer
            raise ::Accounting::RecordVoucherService::Error, t("accounting.vouchers.errors.invoice_party_mismatch")
          end
        end
      end

      # Paid-on-issue invoices settle through their own payment method (cash at
      # confirm, courier remittance, online approval) — only on-account ones are
      # collected by voucher.
      def payable_customer_invoice?(invoice)
        invoice.confirmed? && invoice.on_account? && invoice.balance_due_cents.positive?
      end

      def load_form_collections
        @treasuries = Treasury.active.payable.visible_to(current_user).ordered
        @outstanding = outstanding_targets
        @outstanding_invoices = outstanding_invoices
        @selected_settles ||= params[:settles]
        target = find_settles_target
        @voided_record = target if target.is_a?(::VoucherSettleable) && target.voided_voucher?
        @party_options = ::Accounting::PartyOptions.for_select
        load_categories
      end

      # Everything still owed, or still owed to us, with what is left on each.
      # The same records the Unpaid tab of the expenses and incomes lists offers
      # to pay.
      def outstanding_targets
        movements = requested_direction == Voucher::RECEIPT ? IncomeMovement : ExpenseMovement
        ids = movements.unpaid.select(&:settleable_by_voucher?).map(&:id)
        movements.record_class.where(id: ids).includes(:payment_allocations).order(movements.date_column, :created_at)
      end

      # Open customer invoices a receipt can collect. Supplier invoices are never
      # picked: a payment to the supplier closes the oldest.
      def outstanding_invoices
        return [] unless requested_direction == Voucher::RECEIPT

        CustomerInvoice.outstanding.on_account.includes(:customer).order(:invoice_date, :created_at)
                       .select { |invoice| invoice.balance_due_cents.positive? }
      end

      def voucher_params
        params.require(:voucher).permit(
          :direction, :treasury_id, :voucher_date, :amount_pounds, :counterparty, :notes,
          :party_selection, :location_id
        )
      end

      def vouchers_csv(scope)
        CSV.generate do |csv|
          csv << [
            t("accounting.vouchers.number"), t("accounting.shared.day"),
            t("accounting.vouchers.direction"), t("accounting.shared.amount"),
            t("accounting.shared.treasury"), t("accounting.vouchers.counterparty"),
            t("accounting.vouchers.settles"), t("accounting.shared.category"), t("accounting.shared.branch"),
            t("accounting.shared.recorded_by"), t("accounting.vouchers.status")
          ]
          scope.find_each do |voucher|
            csv << [
              voucher.number,
              voucher.voucher_date,
              t("accounting.vouchers.directions.#{voucher.direction}"),
              helpers.plain_amount(voucher.amount_cents),
              voucher.treasury&.name,
              helpers.voucher_party_label(voucher),
              voucher.payment_allocations.map { |a| helpers.settled_label(a.settles) }.compact.join(" · "),
              voucher.category&.name,
              voucher.location&.name,
              voucher.user&.name,
              voucher.voided? ? t("accounting.vouchers.voided") : t("accounting.vouchers.live")
            ]
          end
        end
      end
    end
  end
end
