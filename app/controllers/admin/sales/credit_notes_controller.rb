# frozen_string_literal: true

module Admin
  module Sales
    class CreditNotesController < BaseController
      include PrintableDocument

      before_action :set_credit_note, only: %i[show print edit update confirm void]
      before_action :require_draft_for_edit, only: %i[edit update]

      # Index columns the user can sort by (?sort=&dir=), as on the invoices
      # list. Numbers are zero-padded, so they sort correctly as text.
      INDEX_SORTS = {
        "number" => "credit_notes.credit_note_number",
        "customer" => "COALESCE(NULLIF(customers.name, ''), customers.phone)",
        "invoice" => "customer_invoices.invoice_number",
        "created_by" => "users.name",
        "date" => "credit_notes.credit_note_date",
        "status" => "credit_notes.status",
        "total" => "credit_notes.total_cents"
      }.freeze

      def index
        @sort = INDEX_SORTS.key?(params[:sort]) ? params[:sort] : "date"
        @sort_direction = if params[:dir].in?(%w[asc desc]) then params[:dir]
                          else (@sort.in?(%w[date total]) ? "desc" : "asc")
                          end
        @status = params[:status].presence_in(CreditNote::STATUSES)
        visible = ownership.credit_notes
        scope = visible.left_joins(:customer, :customer_invoice, :user)
          .includes(:customer, :customer_invoice, :user)
          .order(Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@sort_direction} NULLS LAST, " \
                          "credit_notes.credit_note_date DESC, credit_notes.created_at DESC, credit_notes.id DESC"))
        @customer = ownership.customers.find_by(id: params[:customer_id]) if params[:customer_id].present?
        scope = scope.where(customer: @customer) if @customer
        # A rep limited to their own credit notes has nobody else to pick.
        unless ownership.limited?
          @creators = User.where(id: visible.select(:user_id)).order(:name)
          @creator = @creators.find_by(id: params[:user_id]) if params[:user_id].present?
          scope = scope.where(user_id: @creator.id) if @creator
        end
        @from_date = parse_filter_date(params[:from_date])
        @to_date = parse_filter_date(params[:to_date])
        scope = scope.where(credit_note_date: @from_date..) if @from_date
        scope = scope.where(credit_note_date: ..@to_date) if @to_date
        @query = params[:q].to_s.strip.presence
        if @query
          like = "%#{CreditNote.sanitize_sql_like(@query)}%"
          scope = scope.where("credit_notes.credit_note_number ILIKE :q OR customer_invoices.invoice_number ILIKE :q", q: like)
        end
        # Status counts follow the other filters, not the status itself, so
        # each option says what picking it shows.
        @status_counts = scope.unscope(:order, :includes).group("credit_notes.status").count
        scope = scope.where(status: @status) if @status
        @customers = ownership.customers.order(:name)
        @pagy, @credit_notes = pagy(:offset, scope, limit: 50)
      end

      def new
        @credit_note = CreditNote.new(credit_note_date: Date.current, restock: true,
          location_id: Location.active.ordered.first&.id)
        # Back from "New customer" (Admin::CustomersController#create).
        @credit_note.customer_id = params[:customer_id] if params[:customer_id].present? &&
                                                          ownership.customers.exists?(id: params[:customer_id])
        # "Return" on a customer's invoice row: that invoice and its customer.
        if params[:customer_invoice_id].present? &&
           (invoice = ownership.invoices(CustomerInvoice.confirmed).find_by(id: params[:customer_invoice_id]))
          @credit_note.customer_invoice_id = invoice.id
          @credit_note.customer_id = invoice.customer_id
        end
        @credit_note.credit_note_lines.build
        load_form_data
      end

      def create
        @credit_note = CreditNote.new(credit_note_params)
        @credit_note.user = current_user
        @credit_note.company ||= Current.company
        @credit_note.status = "draft"

        if documents_allowed?(@credit_note) && @credit_note.save
          if params[:commit_action] == "confirm"
            confirm_now(@credit_note)
          else
            redirect_to admin_sales_credit_note_path(@credit_note), notice: t("sales.credit_notes.flash.saved")
          end
        else
          load_form_data
          render :new, status: :unprocessable_entity
        end
      end

      def show; end

      # The credit note on paper, 80 mm or A4 (?size=).
      def print
        render_print_document
      end

      def edit
        load_form_data
      end

      def update
        @credit_note.assign_attributes(credit_note_params)
        if documents_allowed?(@credit_note) && @credit_note.save
          if params[:commit_action] == "confirm"
            confirm_now(@credit_note)
          else
            redirect_to admin_sales_credit_note_path(@credit_note), notice: t("sales.credit_notes.flash.saved")
          end
        else
          load_form_data
          render :edit, status: :unprocessable_entity
        end
      end

      def confirm
        confirm_now(@credit_note)
      end

      # A draft posts nothing yet, so voiding it is just marking it dead — never
      # a confirmed one, which already reduced the customer's balance.
      def void
        unless @credit_note.draft?
          return redirect_to admin_sales_credit_note_path(@credit_note),
            alert: t("sales.credit_notes.flash.cannot_void")
        end
        @credit_note.update!(status: "void")
        redirect_to admin_sales_credit_notes_path, notice: t("sales.credit_notes.flash.voided")
      end

      INVOICE_SEARCH_LIMIT = 50

      # The invoice picker's server search, for invoices past the 200 the form
      # ships with: number, or the customer's name, phone or legacy code.
      # customer_id keeps it to that customer's invoices; with it, a blank q
      # lists that customer's most recent ones (the form asks when the customer
      # changes). The picker itself never sends a q under 2 characters.
      def invoice_search
        query = params[:q].to_s.strip
        customer_id = params[:customer_id].presence
        return render(json: []) if query.length < 2 && !(query.empty? && customer_id)

        invoices = ownership.invoices(CustomerInvoice.confirmed)
        invoices = invoices.where(customer_id: customer_id) if customer_id
        if query.present?
          like = "%#{CustomerInvoice.sanitize_sql_like(query)}%"
          matching_customers = Customer.where(
            "customers.name ILIKE :q OR customers.phone ILIKE :q OR customers.phone_secondary ILIKE :q " \
            "OR customers.legacy_code ILIKE :q", q: like
          ).select(:id)
          invoices = invoices.where("customer_invoices.invoice_number ILIKE :q OR customer_invoices.customer_id IN (#{matching_customers.to_sql})", q: like)
        end
        invoices = invoices.includes(:customer).recent.limit(INVOICE_SEARCH_LIMIT)
        render json: invoices.map { |invoice| helpers.credit_note_invoice_option(invoice) }
      end

      # What the form needs for one invoice picked from the server search: the
      # prices paid on it and its bundles left to return (as load_form_data
      # gives the preloaded ones). credit_note_id: the draft being edited, whose
      # own returns don't count against what is left.
      def invoice_data
        invoice = ownership.invoices(CustomerInvoice.confirmed).find(params[:invoice_id])
        @credit_note = params[:credit_note_id].present? ? ownership.credit_notes(CreditNote.all).find(params[:credit_note_id]) : CreditNote.new
        by_invoice, bundle_data = invoice_bundles_for([invoice])
        render json: { prices: paid_prices_for([invoice]), invoice_bundles: by_invoice, bundles: bundle_data }
      end

      private

      # Only a draft has posted nothing yet; a confirmed one already moved stock
      # and the customer balance.
      def require_draft_for_edit
        return if @credit_note.draft?

        redirect_to admin_sales_credit_note_path(@credit_note), alert: t("sales.credit_notes.flash.cannot_edit")
      end

      def confirm_now(credit_note)
        ::Sales::ConfirmCreditNoteService.new(credit_note, current_user).call
        redirect_to admin_sales_credit_note_path(credit_note), notice: t("sales.credit_notes.flash.confirmed")
      rescue ::Sales::ConfirmCreditNoteService::Error => e
        redirect_to admin_sales_credit_note_path(credit_note), alert: e.message
      end

      # Someone else's credit note is a 404 for a rep (Sales::OwnershipScope).
      def set_credit_note
        @credit_note = ownership.credit_notes(CreditNote.all).find(params[:id])
      end

      def ownership
        @ownership ||= ::Sales::OwnershipScope.for(current_user)
      end

      def parse_filter_date(value)
        Date.iso8601(value) if value.present?
      rescue Date::Error
        nil
      end

      # A rep can credit only their own customer, against an invoice they can see.
      def documents_allowed?(credit_note)
        if credit_note.customer_id.present? && !ownership.customers.exists?(id: credit_note.customer_id)
          credit_note.errors.add(:customer_id, t("sales.ownership.customer_not_yours"))
        end
        if credit_note.customer_invoice_id.present? && !ownership.invoices.exists?(id: credit_note.customer_invoice_id)
          credit_note.errors.add(:customer_invoice_id, t("sales.ownership.invoice_not_yours"))
        end
        credit_note.errors.empty?
      end

      def load_form_data
        # Every customer, as on the invoice form: a regular customer bought on an
        # invoice too and can return goods. A draft keeps its own, deleted or not.
        @customers = ownership.customers
          .where("customers.deleted_at IS NULL OR customers.id = ?", @credit_note&.customer_id).order(:name)
        @locations = Location.active.ordered
        # Preloaded for available_units, which the form calls on every product.
        @ingredients = Ingredient.active.stocked.includes(:unit_ref, ingredient_units: :unit_ref).order(:name)
        # With a customer picked, only that customer's invoices (the form's
        # credit-note-invoice-filter keeps this in step when the customer changes).
        invoices = ownership.invoices(CustomerInvoice.confirmed)
        invoices = invoices.where(customer_id: @credit_note.customer_id) if @credit_note.customer_id
        @invoices = invoices.includes(:customer).recent.limit(200).to_a
        # A draft being edited keeps its invoice in the list even when older.
        linked = @credit_note.customer_invoice
        @invoices << linked if linked && @invoices.exclude?(linked)
        @invoice_prices = paid_prices_for(@invoices)
        @invoice_bundles, @bundle_data = invoice_bundles_for(@invoices)
      end

      # The bundles on each given invoice that still have some left to return:
      # [{ invoice_id => [[label, invoice_bundle_id], ...] } for the picker,
      #  { invoice_bundle_id => { price, contents, families } } for the price and
      #  products shown (the customer-invoice-lines controller)].
      def invoice_bundles_for(invoices)
        invoice_bundles = CustomerInvoiceBundle.where(customer_invoice_id: invoices.map(&:id))
          .includes(customer_invoice_lines: %i[ingredient unit_ref])
        by_invoice = {}
        bundle_data = {}
        invoice_bundles.each do |invoice_bundle|
          left = invoice_bundle.returnable_quantity(except: @credit_note)
          picked = @credit_note.credit_note_bundles.any? { |b| b.customer_invoice_bundle_id == invoice_bundle.id }
          next if left <= 0 && !picked

          (by_invoice[invoice_bundle.customer_invoice_id] ||= []) <<
            [t("sales.credit_notes.form.bundle_left", name: invoice_bundle.name, count: left), invoice_bundle.id]
          per = invoice_bundle.quantity.to_i
          families = ProductFamily.where(id: invoice_bundle.variant_picks.keys).index_by { |f| f.id.to_s }
          probe = CreditNoteBundle.new(customer_invoice_bundle: invoice_bundle, credit_note: @credit_note)
          bundle_data[invoice_bundle.id] = {
            price: (invoice_bundle.paid_per_bundle_cents / 100.0).round(2),
            contents: invoice_bundle.customer_invoice_lines.reject(&:bundle_family_id).map do |line|
              "#{helpers.sales_quantity_value(line.quantity.to_d / per)} #{helpers.ingredient_unit_label(line.unit.presence || line.ingredient.unit)} × #{line.ingredient.name}"
            end + invoice_bundle.variant_picks.map do |family_id, entry|
              "#{entry["per"]} × #{t("sales.bundles.any_variant", name: families[family_id]&.name)}"
            end,
            families: invoice_bundle.variant_picks.map do |family_id, entry|
              { id: family_id, name: families[family_id]&.name, per: entry["per"].to_i,
                caps: probe.returnable_variants(family_id) }
            end
          }
        end
        [by_invoice, bundle_data]
      end

      # { invoice_id => { ingredient_id => { unit => price in pounds } } }: what the
      # customer actually paid per unit on each invoice (after the
      # invoice discount), so a return against an invoice credits that, not the
      # product's list price. A product on several lines in the same unit
      # averages them. Only loose lines: a bundle comes back whole, at its own
      # price (see load_invoice_bundles).
      def paid_prices_for(invoices)
        CustomerInvoiceLine.where(customer_invoice_id: invoices.map(&:id), customer_invoice_bundle_id: nil)
          .left_joins(:unit_ref)
          .group("customer_invoice_lines.customer_invoice_id", "customer_invoice_lines.ingredient_id", "units.name")
          .pluck(Arel.sql("customer_invoice_lines.customer_invoice_id"), Arel.sql("customer_invoice_lines.ingredient_id"),
                 Arel.sql("units.name"), Arel.sql("SUM(customer_invoice_lines.quantity)"),
                 Arel.sql("SUM(customer_invoice_lines.line_total_cents - customer_invoice_lines.discount_share_cents)"))
          .each_with_object({}) do |(invoice_id, ingredient_id, unit, qty, cents), out|
            next unless qty.to_d.positive?

            out[invoice_id] ||= {}
            (out[invoice_id][ingredient_id] ||= {})[unit] = (cents.to_d / qty.to_d / 100).round(2).to_f
          end
      end

      def credit_note_params
        params.require(:credit_note).permit(
          :customer_id, :location_id, :customer_invoice_id, :credit_note_date, :restock, :notes,
          credit_note_lines_attributes: %i[id ingredient_id quantity unit unit_price_pounds _destroy],
          credit_note_bundles_attributes: %i[id customer_invoice_bundle_id quantity variant_picks_json _destroy]
        )
      end
    end
  end
end
