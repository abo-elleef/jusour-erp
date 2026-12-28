# frozen_string_literal: true

module Admin
  module Sales
    class CustomerInvoicesController < BaseController
      include PrintableDocument

      TAB_FRAME = "customer_invoice_tab"
      TABS = %w[details tickets timeline].freeze

      before_action :set_invoice, only: %i[show print edit update confirm approve_payment reject_payment withdraw_payments mark_dispatched complete_shipping void attach_payment_proof_image update_shipping_proof]
      before_action :require_own_invoice, except: %i[index new create customer_addresses customer_credit]
      before_action :require_stage_visible, only: %i[show print edit update update_shipping_proof]
      before_action :require_draft_for_edit, only: %i[edit update]
      before_action :require_draft_for_confirm, only: :confirm
      before_action :require_payment_approver, only: %i[approve_payment reject_payment]
      before_action -> { require_sales_permission("sales:dispatch") }, only: :mark_dispatched
      before_action -> { require_sales_permission("sales:complete_shipping") }, only: :complete_shipping
      before_action :require_shipping_proof_permission, only: :update_shipping_proof

      # Index columns the user can sort by (?sort=&dir=). Default is the old
      # fixed order: newest invoice date first. Invoice numbers are zero-padded
      # (SI-2026-00042), so they sort correctly as text.
      INDEX_SORTS = {
        "number" => "customer_invoices.invoice_number",
        "customer" => "COALESCE(NULLIF(customers.name, ''), customers.phone)",
        "salesperson" => "sellers.name",
        "date" => "customer_invoices.invoice_date",
        "status" => "customer_invoices.status",
        "shipping" => "customer_invoices.shipping_status",
        "total" => "customer_invoices.total_cents",
        # Historical invoices show "—" for balance (settled outside the system),
        # so they sort as blank (last) rather than as their full total.
        "balance" => "(CASE WHEN customer_invoices.status = 'historical' THEN NULL " \
                     "ELSE customer_invoices.total_cents - customer_invoices.amount_paid_cents END)"
      }.freeze

      SELLER_ID_SQL = "COALESCE(customer_invoices.salesperson_id, customer_invoices.user_id)"

      def index
        @sort = INDEX_SORTS.key?(params[:sort]) ? params[:sort] : "date"
        @sort_direction = if params[:dir].in?(%w[asc desc]) then params[:dir]
                          else (@sort.in?(%w[date total balance]) ? "desc" : "asc")
                          end
        @status = params[:status].presence_in(%w[draft pending_payment_confirmation confirmed historical void])
        @shipping = params[:shipping].presence_in(CustomerInvoice::SHIPPING_STATUSES)
        visible = ownership.invoices
        # The seller is the salesperson, else whoever recorded the invoice
        # (older rows have no salesperson) — same rule as the show page.
        scope = visible.left_joins(:customer).includes(:customer, :location, :salesperson, :user, :invoice_payments)
          .joins("LEFT JOIN users sellers ON sellers.id = #{SELLER_ID_SQL}")
          .order(Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@sort_direction} NULLS LAST, " \
                          "customer_invoices.invoice_date DESC, customer_invoices.created_at DESC, customer_invoices.id DESC"))
        @customer = ownership.customers.find_by(id: params[:customer_id]) if params[:customer_id].present?
        scope = scope.where(customer: @customer) if @customer
        # A rep limited to their own invoices has nobody else to pick.
        unless ownership.limited?
          @salespeople = User.where(id: visible.select(Arel.sql(SELLER_ID_SQL))).order(:name)
          @salesperson = @salespeople.find_by(id: params[:salesperson_id]) if params[:salesperson_id].present?
          scope = scope.where("#{SELLER_ID_SQL} = ?", @salesperson.id) if @salesperson
        end
        @from_date = parse_filter_date(params[:from_date])
        @to_date = parse_filter_date(params[:to_date])
        scope = scope.where(invoice_date: @from_date..) if @from_date
        scope = scope.where(invoice_date: ..@to_date) if @to_date
        @tracking = params[:tracking].to_s.strip.presence
        if @tracking
          scope = scope.where("customer_invoices.shipping_tracking_number ILIKE ?",
            "%#{CustomerInvoice.sanitize_sql_like(@tracking)}%")
        end
        # Chip counts follow the customer/date/tracking filters but not the
        # status chips themselves, so each chip says what clicking it shows.
        counted = scope.unscope(:order, :includes)
        @status_counts = counted.group("customer_invoices.status").count
        @shipping_counts = counted.confirmed.group("customer_invoices.shipping_status").count
        scope = scope.where(status: @status) if @status
        scope = scope.where(shipping_status: @shipping) if @shipping
        @customers = ownership.customers.order(:name)
        @pagy, @invoices = pagy(:offset, scope, limit: 50)
        @filter_stages = filter_stages(visible)
      end

      def new
        @invoice = CustomerInvoice.new(invoice_date: Date.current, location_id: default_location&.id,
          submission_token: SecureRandom.uuid,
          fulfillment_method: "delivery",
          customer_id: ownership.customers.kept.find_by(id: params[:customer_id])&.id)
        @invoice.customer_invoice_lines.build
        @invoice.delivery_address = @invoice.customer&.default_address&.address
        load_form_data
        # A new sale starts on online payment; on account only when the company
        # has no online method to pick. The column default stays on_account.
        @invoice.payment_method = CustomerInvoice::ONLINE if @sales_payment_methods.any?
      end

      # The picked customer's saved addresses, default first — the invoice form
      # fills its delivery address from these when the customer changes.
      def customer_addresses
        customer = ownership.customers.find_by(id: params[:customer_id])
        addresses = customer ? customer.addresses.ordered : CustomerAddress.none
        render json: addresses.map { |a| { id: a.id, label: a.display_label, address: a.address, default: a.is_default? } }
      end

      # The picked customer's spendable credit, shown under the payment method
      # when "from customer credit" is chosen, and offered first for the methods
      # that can collect the rest. Confirm checks it again.
      def customer_credit
        customer = ownership.customers.find_by(id: params[:customer_id])
        cents = customer ? customer.available_credit_cents : 0
        render json: { cents: cents, label: t("sales.customer_invoices.available_credit", amount: helpers.format_amount(cents)) }
      end

      def create
        return if redirect_to_already_saved

        @invoice = CustomerInvoice.new(invoice_params)
        @invoice.submission_token = params.dig(:customer_invoice, :submission_token)
        @invoice.user = current_user
        @invoice.company ||= Current.company
        @invoice.status = "draft"

        if customer_allowed?(@invoice) && @invoice.save
          log_image_upload(:payment_proof_attached) if params.dig(:customer_invoice, :payment_proof_image).present?
          if params[:commit_action] == "confirm"
            confirm_now
          else
            redirect_to admin_sales_customer_invoice_path(@invoice),
              notice: t("sales.customer_invoices.flash.saved")
          end
        # The same form may have been saved by a parallel request since the
        # check above, which then shows up here as a taken invoice number.
        elsif !redirect_to_already_saved
          load_form_data
          render :new, status: :unprocessable_entity
        end
      rescue ActiveRecord::RecordNotUnique
        raise unless redirect_to_already_saved
      end

      # A draft hasn't posted anything yet (no stock deducted, no AR/treasury
      # entry) — nothing to reverse, so it's the only state this edits in
      # place. A confirmed invoice is a settled document, same reasoning as
      # Voucher/CreditNote: move it through states, don't rewrite it.
      def edit
        load_form_data
      end

      def update
        @invoice.assign_attributes(invoice_params)
        if customer_allowed?(@invoice) && @invoice.save
          log_image_upload(:payment_proof_attached) if params.dig(:customer_invoice, :payment_proof_image).present?
          if params[:commit_action] == "confirm"
            confirm_now
          else
            redirect_to admin_sales_customer_invoice_path(@invoice),
              notice: t("sales.customer_invoices.flash.saved")
          end
        else
          load_form_data
          render :edit, status: :unprocessable_entity
        end
      end

      # Header + one tab frame (?tab=): details, tickets, timeline. A full page
      # load renders the active tab inline; a tab click asks for just the frame.
      def show
        @tabs = visible_tabs
        @tab = @tabs.include?(params[:tab]) ? params[:tab] : @tabs.first
        @tab_counts = {}
        @tab_counts["tickets"] = invoice_tickets.count if @tabs.include?("tickets")
        return unless turbo_frame_request_id == TAB_FRAME

        # The admin layout is set explicitly and would override turbo-rails'
        # bare frame layout.
        render "tab", layout: "turbo_rails/frame"
      end

      def confirm
        confirm_now
      end

      # The invoice on paper, 80 mm or A4 (?size=).
      def print
        render_print_document
      end

      # Approving a pending online payment re-enters ConfirmCustomerInvoiceService —
      # the invoice is no longer draft, so it falls straight through to settle_now!.
      # An invoice paid by several methods is approved one payment at a time
      # (?payment_id=), and confirmed by the approval that leaves none waiting.
      def approve_payment
        return confirm_now unless @invoice.split?

        result = ::Sales::InvoicePayments.new(@invoice, current_user).approve!(params[:payment_id])
        redirect_after_change(@invoice, notice: t("sales.customer_invoices.flash.#{result ? "confirmed" : "payment_approved"}"))
      rescue ::Sales::InvoicePayments::Error, ::Sales::ConfirmCustomerInvoiceService::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice), alert: e.message
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.error("[ApproveInvoicePayment] #{e.class}: #{e.message}")
        redirect_to admin_sales_customer_invoice_path(@invoice),
          alert: t("sales.customer_invoices.flash.confirm_failed", error: e.message)
      end

      # A split invoice taken back to draft before everyone approved. What was
      # already received stays received.
      def withdraw_payments
        ::Sales::InvoicePayments.new(@invoice, current_user).withdraw!
        redirect_after_change(@invoice, notice: t("sales.customer_invoices.flash.payments_withdrawn"))
      rescue ::Sales::InvoicePayments::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice), alert: e.message
      end

      def reject_payment
        if @invoice.split?
          ::Sales::InvoicePayments.new(@invoice, current_user).reject!(params[:payment_id])
          redirect_after_change(@invoice, notice: t("sales.customer_invoices.flash.payment_rejected"))
          return
        end

        unless @invoice.pending_payment_confirmation?
          redirect_to admin_sales_customer_invoice_path(@invoice), alert: t("sales.customer_invoices.errors.not_pending")
          return
        end

        @invoice.update!(status: "draft")
        redirect_after_change(@invoice, notice: t("sales.customer_invoices.flash.payment_rejected"))
      rescue ::Sales::InvoicePayments::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice), alert: e.message
      end

      # "dispatch" is reserved by ActionController::Metal (the core method that
      # invokes an action) — naming this action that would shadow it.
      #
      # The waybill photo and tracking number are optional here. They're
      # assigned before the service runs so its own update! saves them in the
      # same transaction: a bad image refuses the whole dispatch (nothing is
      # charged) instead of leaving a shipped invoice with a half-saved proof.
      def mark_dispatched
        @invoice.assign_attributes(shipping_proof_params)
        ::Sales::DispatchCustomerInvoiceService.new(@invoice, current_user).call
        log_image_upload(:waybill_attached) if shipping_proof_params.key?(:waybill_image)
        redirect_after_change(@invoice, notice: t("sales.customer_invoices.flash.dispatched"))
      rescue ::Sales::DispatchCustomerInvoiceService::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice), alert: e.message
      # Anything else (e.g. a ledger/journal failure) would otherwise 422 and look
      # like nothing happened — the invoice silently stays undispatched. Surface it,
      # same as confirm_now does.
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.error("[DispatchCustomerInvoice] #{e.class}: #{e.message}")
        redirect_to admin_sales_customer_invoice_path(@invoice),
          alert: t("sales.customer_invoices.flash.dispatch_failed", error: e.message)
      end

      # The courier's system shows the order delivered. No money moves.
      def complete_shipping
        ::Sales::CompleteShippingService.new(@invoice, current_user).call
        redirect_after_change(@invoice, notice: t("sales.customer_invoices.flash.shipping_completed"))
      rescue ::Sales::CompleteShippingService::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice), alert: e.message
      end

      # A draft (including one bounced back here by reject_payment) or a still-
      # pending invoice posts nothing yet, so voiding it is just marking it
      # dead — same reasoning as Sales::CreditNotesController#void.
      #
      # A confirmed invoice already posted stock and money, so it is cancelled
      # through Sales::CancelCustomerInvoiceService, which undoes both and
      # needs a reason. One paid by card on the website is refunded first.
      def void
        if @invoice.confirmed? && @invoice.paid_by_gateway?
          return require_sales_permission("orders:refund") unless current_user.can?("orders:refund")

          ::StorefrontOrders::CancelPaidInvoice.call(invoice: @invoice, user: current_user, reason: params[:void_reason])
          redirect_to admin_sales_customer_invoice_path(@invoice), notice: t("sales.customer_invoices.flash.cancelled_and_refunded")
          return
        end

        if @invoice.confirmed?
          ::Sales::CancelCustomerInvoiceService.new(@invoice, current_user, reason: params[:void_reason]).call
          redirect_to admin_sales_customer_invoice_path(@invoice), notice: t("sales.customer_invoices.flash.cancelled")
          return
        end

        unless @invoice.voidable?
          redirect_to admin_sales_customer_invoice_path(@invoice), alert: t("sales.customer_invoices.errors.cannot_void")
          return
        end

        @invoice.update!(status: "void", voided_at: Time.current, voided_by: current_user)
        redirect_to admin_sales_customer_invoices_path, notice: t("sales.customer_invoices.flash.voided")
      rescue ::Sales::CancelCustomerInvoiceService::Error, ::StorefrontOrders::CancelPaidInvoice::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice), alert: e.message
      end

      # Mirrors Admin::Inventory::VendorInvoicesController#attach_invoice_image:
      # one attachment, replace to change, no delete route.
      def attach_payment_proof_image
        if @invoice.void?
          redirect_to admin_sales_customer_invoice_path(@invoice),
            alert: t("sales.customer_invoices.flash.cannot_attach_payment_proof")
          return
        end

        image = params.dig(:customer_invoice, :payment_proof_image)
        if image.blank?
          redirect_to admin_sales_customer_invoice_path(@invoice),
            alert: t("sales.customer_invoices.flash.payment_proof_required")
          return
        end

        @invoice.payment_proof_image.attach(image)
        log_image_upload(:payment_proof_attached)
        redirect_to admin_sales_customer_invoice_path(@invoice),
          notice: t("sales.customer_invoices.flash.payment_proof_attached")
      end

      # Adds or changes the waybill photo / tracking number after dispatch.
      # A blank tracking number clears it; a blank photo keeps the current one
      # (replace to change, no delete — same as the payment proof).
      def update_shipping_proof
        unless @invoice.delivery? && @invoice.shipping_proof_editable?
          redirect_to admin_sales_customer_invoice_path(@invoice),
            alert: t("sales.customer_invoices.flash.cannot_update_shipping_proof")
          return
        end

        attrs = shipping_proof_params
        attrs[:shipping_tracking_number] = params.dig(:customer_invoice, :shipping_tracking_number).to_s
        if @invoice.update(attrs)
          log_image_upload(:waybill_attached) if attrs.key?(:waybill_image)
          redirect_to admin_sales_customer_invoice_path(@invoice),
            notice: t("sales.customer_invoices.flash.shipping_proof_saved")
        else
          redirect_to admin_sales_customer_invoice_path(@invoice),
            alert: @invoice.errors.full_messages.to_sentence
        end
      end

      private

      # The same "new invoice" form sent twice (double tap, network retry): open
      # the invoice the first one saved instead of saving another. The unique
      # index on submission_token is what guarantees it; this finds the first.
      def redirect_to_already_saved
        token = params.dig(:customer_invoice, :submission_token)
        return false if token.blank?

        saved = CustomerInvoice.find_by(submission_token: token, user_id: current_user.id)
        return false unless saved

        redirect_after_change(saved,
          notice: t("sales.customer_invoices.flash.already_saved", number: saved.invoice_number))
        true
      end

      # Tickets only where the ticket desk runs and for people who work it —
      # the same gate the tickets tab used as a section.
      def visible_tabs
        tickets = ::Sales::OwnershipScope.applies_to?(Current.company) && Ticket.worker?(current_user)
        tickets ? TABS : TABS - ["tickets"]
      end

      def invoice_tickets
        ::Sales::OwnershipScope.for(current_user).tickets(@invoice.tickets)
      end

      # Photos are attachments, not columns, so the invoice's own audits never
      # see them; the timeline reads these entries instead.
      def log_image_upload(action)
        AuditLogEntry.record!(action: action.to_s, record: @invoice, user: current_user, ip_address: request.remote_ip)
      end

      # Only what was actually sent: a blank file field means "keep the photo".
      def shipping_proof_params
        raw = params.fetch(:customer_invoice, {}).permit(:shipping_tracking_number, :waybill_image)
        raw.to_h.symbolize_keys.select { |_key, value| value.present? }
      end

      def require_shipping_proof_permission
        return if current_user.can?("sales:dispatch") || current_user.can?("sales:complete_shipping")

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_sales_customer_invoice_path(@invoice)
      end

      # Stages the status/shipping filter chips and count cards are shown for:
      # every stage for the owner and unconfigured roles; otherwise the stages
      # the role may see (Sales::StageVisibility) plus any stage the user's own
      # always-visible invoices are in, so a chip never leads only to nothing.
      def filter_stages(visible)
        return CustomerInvoice::STAGES if ::Sales::StageVisibility.all_stages?(current_user)

        own = visible.distinct.pluck(:status, :shipping_status).map do |status, shipping|
          status == "confirmed" && shipping.present? ? shipping : status
        end
        ::Sales::StageVisibility.visible_stages(current_user) | own
      end

      def confirm_now
        result = ::Sales::ConfirmCustomerInvoiceService.new(@invoice || CustomerInvoice.find(params[:id]), current_user).call
        key = if result.pending_confirmation
                "submitted_for_confirmation"
              elsif result.credit_warning
                "confirmed_with_warning"
              else
                "confirmed"
              end
        redirect_after_change(result.invoice, notice: t("sales.customer_invoices.flash.#{key}"))
      rescue ::Sales::ConfirmCustomerInvoiceService::CreditBlocked => e
        redirect_to admin_sales_customer_invoice_path(@invoice || CustomerInvoice.find(params[:id])), alert: e.message
      rescue ::Sales::ConfirmCustomerInvoiceService::Error => e
        redirect_to admin_sales_customer_invoice_path(@invoice || CustomerInvoice.find(params[:id])), alert: e.message
      # Anything else (e.g. a ledger/journal failure) would otherwise 500 and look
      # like "nothing happened" — the invoice silently stays a draft. Surface it.
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.error("[ConfirmCustomerInvoice] #{e.class}: #{e.message}")
        redirect_to admin_sales_customer_invoice_path(@invoice || CustomerInvoice.find(params[:id])),
          alert: t("sales.customer_invoices.flash.confirm_failed", error: e.message)
      end

      def set_invoice
        @invoice = CustomerInvoice.find(params[:id])
      end

      # After an action moves an invoice to a stage this user's role can't see
      # (e.g. a wallet holder approves a payment and it goes on to shipping),
      # land them back on their list with the success message rather than on a
      # page that would refuse them.
      def redirect_after_change(invoice, notice:)
        if ownership.can_see_invoice?(invoice.reload)
          redirect_to admin_sales_customer_invoice_path(invoice), notice: notice
        elsif ::Sales::PaymentApproval.approver_anywhere?(current_user)
          redirect_to admin_sales_customer_invoices_path(status: "pending_payment_confirmation"), notice: notice
        else
          redirect_to admin_sales_customer_invoices_path, notice: notice
        end
      end

      def parse_filter_date(value)
        Date.iso8601(value) if value.present?
      rescue Date::Error
        nil
      end

      def require_draft_for_edit
        return if @invoice.draft?

        redirect_to admin_sales_customer_invoice_path(@invoice), alert: t("sales.customer_invoices.errors.not_draft_for_edit")
      end

      # Confirming an invoice that is already waiting would approve its payment,
      # which is only for approve_payment and its approver check. A second click
      # on Confirm lands here.
      def require_draft_for_confirm
        return if @invoice.draft?

        redirect_to admin_sales_customer_invoice_path(@invoice), alert: t("sales.customer_invoices.errors.not_draft")
      end

      # The method's own approvers when it has any, else sales:confirm_payments
      # (Sales::PaymentApproval). The owner can always approve.
      # The owner's role × stage grid (Sales::StageVisibility) — your own
      # invoices and approvals you're responsible for always stay visible.
      def require_stage_visible
        return if ownership.can_see_invoice?(@invoice)

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_sales_customer_invoices_path
      end

      # Someone else's invoice (Sales::OwnershipScope) — answer as if it didn't
      # exist rather than say whose it is.
      def require_own_invoice
        raise ActiveRecord::RecordNotFound unless ownership.owns_invoice?(@invoice)
      end

      def ownership
        @ownership ||= ::Sales::OwnershipScope.for(current_user)
      end

      # A rep can't invoice another rep's customer. Checked only when the
      # customer is being set, so an old draft keeps saving.
      def customer_allowed?(invoice)
        return true unless invoice.new_record? || invoice.customer_id_changed?
        return true if invoice.customer_id.blank? || ownership.customers.exists?(id: invoice.customer_id)

        invoice.errors.add(:customer_id, t("sales.ownership.customer_not_yours"))
        false
      end

      def require_payment_approver
        if @invoice.split?
          payment = @invoice.invoice_payments.find(params[:payment_id])
          return if ::Sales::PaymentApproval.can_approve_method?(current_user, payment.sales_payment_method)
        elsif ::Sales::PaymentApproval.can_approve?(current_user, @invoice)
          return
        end

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_sales_customer_invoice_path(@invoice)
      end

      def require_sales_permission(key)
        return if current_user.can?(key)

        flash[:alert] = t("flash.access_denied")
        redirect_to(@invoice ? admin_sales_customer_invoice_path(@invoice) : admin_sales_customer_invoices_path)
      end

      def load_form_data
        # Every customer, not just commercial ones: the distribution vertical sells
        # to walk-in doctors through this same form, settling at the counter. Credit
        # is still controlled where it matters — at confirm, against the limits.
        # A rep picks only their own customers; an existing draft keeps its own.
        customers = ownership.customers.kept
        if @invoice&.persisted? && @invoice.customer_id_in_database
          customers = customers.or(Customer.where(id: @invoice.customer_id_in_database))
        end
        @customers = customers.order(:name)
        @locations = Location.active.ordered
        # Preloaded for available_units, which the form calls on every product.
        @ingredients = Ingredient.active.stocked.includes(:unit_ref, ingredient_units: :unit_ref).order(:name)
        # Bundles sellable today, plus any already on this draft (it keeps
        # them even if they have since ended or been switched off).
        on_invoice = @invoice ? @invoice.customer_invoice_bundles.map(&:bundle_id).compact : []
        @bundles = Bundle.available_on(Date.current).or(Bundle.where(id: on_invoice))
          .includes(bundle_items: %i[ingredient product_family]).ordered
        @shipping_companies = ShippingCompany.active.ordered
        @sales_payment_methods = ::Sales::PaymentMethod.active.manual.ordered
        # Teammates the sale can be credited to (drives their bonus).
        @salespeople = User.where(company_id: Current.company.id).active.order(:name)
      end

      def default_location
        Location.default_sales_location
      end

      def invoice_params
        params.require(:customer_invoice).permit(
          :customer_id, :location_id, :invoice_date, :notes, :salesperson_id, :payment_method, :use_customer_credit,
          :fulfillment_method, :shipping_company_id, :sales_payment_method_id,
          :delivery_fee_pounds, :standard_delivery_fee_pounds, :payment_proof_image,
          :discount_type, :discount_percent, :discount_amount_pounds, :discount_notes,
          :delivery_address, :save_address_to_customer,
          customer_invoice_lines_attributes: %i[id ingredient_id quantity unit unit_price_pounds _destroy],
          # No price here: a bundle's price is copied from the bundle, never typed.
          customer_invoice_bundles_attributes: %i[id bundle_id quantity variant_picks_json _destroy],
          invoice_payments_attributes: %i[id method_choice amount_pounds proof_image _destroy]
        )
      end
    end
  end
end
