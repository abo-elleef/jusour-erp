# frozen_string_literal: true

module Printing
  module Escpos
    class ReceiptBuilder
      def initialize(order, printer:)
        @order   = order
        @printer = printer
      end

      # Returns raw ESC/POS bytes to send to the printer.
      def build
        compose(Document.new(width: line_width)).to_bytes
      end

      # Returns a DebugDocument with entries captured for browser preview.
      # Only used when PRINT_DEBUG=true.
      def build_debug
        doc = DebugDocument.new(width: line_width)
        compose(doc)
        doc
      end

      private

      def compose(doc)
        restaurant = @order.company.receipt_name(location: @order.location)

        # ── Logo ───────────────────────────────────────────────────────────
        doc.align(:center)
        doc.receipt_logo(location: @order.location, company: @order.company)

        # ── Header ─────────────────────────────────────────────────────────
        # Logo, shop name, number, date and order type close together, as one block.
        doc.align(:center)
        doc.tight do
          doc.bold
          doc.text(restaurant)
          doc.double_height
          doc.text(@order.display_number)
          doc.double_height(false)
          doc.bold(false)
          doc.text(@order.ticket_time.strftime("%d/%m/%Y %I:%M %p"))
          doc.bold
          doc.double_height
          doc.text(@order.fulfillment_summary)
          doc.double_height(false)
          doc.bold(false)
        end
        compose_void_banner(doc) if @order.cancelled?
        # Who and where, bold so the courier/dispatcher reads them at a glance; the phone
        # is double height too.
        doc.bold
        if @order.customer
          doc.blank
          doc.text(@order.customer.display_name, bold: true) if @order.customer.name.present?
          doc.double_height
          @order.customer.contact_phones.each { |p| doc.text(p) }
          doc.double_height(false)
        end
        # Where the courier has to go — the order's own address, not the customer's list.
        doc.text(@order.delivery_address, bold: true) if @order.delivery? && @order.delivery_address.present?
        doc.bold(false)
        doc.blank

        # ── Items table ────────────────────────────────────────────────────
        doc.align(:left)
        doc.separator
        doc.row3(I18n.t("printing.receipt.item"), I18n.t("printing.receipt.qty"), I18n.t("printing.receipt.price"))
        doc.separator

        OrderItem.in_menu_order(@order.order_items.includes(:order_item_modifiers, :combo, :order_discounts, menu_item: :category)).each do |item|
          # Item name bold, and its modifiers/note bold at the regular size, so the
          # dish and its details stand out from the prices around them.
          doc.row3(item.display_name, item.quantity.to_s, format_money(item.line_total_cents), bold_label: true)
          # Every modifier and the note on one line, like the station tickets.
          TicketItemsTable.detail_lines(item, limit: detail_chars).each do |line|
            doc.modifier_text(line, bold: true, pt: ArabicImageRenderer::FONT_SIZE_PT)
          end
          doc.separator
        end

        # ── Totals ─────────────────────────────────────────────────────────
        doc.blank
        doc.row(I18n.t("printing.receipt.subtotal"), format_money(@order.subtotal_cents))
        if @order.discount_cents.positive?
          doc.row(@order.discount_label("printing.receipt.discount"), "-#{format_money(@order.discount_cents)}")
        end
        doc.row(I18n.t("printing.receipt.tip"), format_money(@order.tip_cents)) if @order.tip_cents.positive?

        if @order.standard_delivery_fee_cents.positive?
          # What the dispatcher takes from the driver on a cash delivery: the driver
          # keeps the delivery fee out of what they collected (see
          # Order#apply_delivery_fee!). It comes before the fee and the total, big and
          # boxed in, so it is the first number the dispatcher's eye lands on. Under an
          # area's offer it goes below the total instead (see below).
          if @order.delivery? && !@order.delivery_fee_discount_cents.positive?
            doc.separator
            compose_driver_amount(doc, "total_without_delivery")
            doc.separator
          end
          doc.row(I18n.t("printing.receipt.delivery_fee"), format_money(@order.standard_delivery_fee_cents))
          if @order.delivery_fee_discount_cents.positive?
            doc.row(I18n.t("delivery_offer.discount"), "-#{format_money(@order.delivery_fee_discount_cents)}")
          end
        end

        # The total in the same big, boxed style as the net payment above it.
        doc.separator
        doc.row(I18n.t("printing.receipt.total"), format_money(@order.total_cents),
                bold_label: true, bold_value: true)
        doc.separator

        # Under an area's offer the driver still keeps the whole fee, so what they owe
        # is less than the food. Among the customer's sums it would not add up, so it
        # comes after the total, under its own name.
        if @order.delivery? && @order.delivery_fee_discount_cents.positive?
          compose_driver_amount(doc, "due_from_driver")
          doc.separator
        end

        compose_payments(doc)
        compose_change(doc)
        compose_refunded(doc) if @order.cancelled?
        doc.rule

        if @order.notes.present?
          doc.blank
          doc.align(:center)
          doc.bold
          doc.text(I18n.t("printing.receipt.order_notes"), bold: true)
          # The note itself bold too, like the rest of the print.
          doc.text(@order.notes, bold: true)
          doc.bold(false)
          doc.rule
        end

        if @order.customer
          doc.blank
          doc.align(:center)
          doc.text(I18n.t("printing.receipt.loyalty", points: @order.customer.loyalty_points))
        end

        compose_claim_qr(doc)

        doc.blank
        doc.align(:center)
        footer = Printing::Config.receipt_footer_text.presence || I18n.t("printing.receipt.thank_you")
        doc.text(footer)
        doc.cut
        doc
      end

      # The item column is the right 54% of the paper (price and quantity take the
      # rest), so the detail line wraps sooner than on a kitchen ticket; bold, so a
      # little sooner than plain text would.
      RECEIPT_DETAIL_CHARS_RATIO = 0.47

      def detail_chars
        (line_width * RECEIPT_DETAIL_CHARS_RATIO).floor
      end

      def line_width
        @printer.paper_width == "58mm" ? 32 : 42
      end

      def format_money(cents)
        Money.new(cents.to_i).format(symbol: false)
      end

      # The guest scans it to link the order to their phone on the online receipt
      # (ReceiptsController#claim). Only on an order with no customer yet.
      def compose_claim_qr(doc)
        return unless @order.receipt_claim_offered? && @order.receipt_token.present?
        return unless Receipts::PublicUrl.available?

        doc.blank
        doc.align(:center)
        doc.text(I18n.t("printing.receipt.claim_qr"), bold: true)
        doc.qr(Receipts::PublicUrl.for(@order))
      end

      def compose_driver_amount(doc, label)
        doc.row(I18n.t("printing.receipt.#{label}"),
                format_money(@order.total_cents - @order.standard_delivery_fee_cents),
                bold_label: true, bold_value: true)
      end

      def compose_payments(doc)
        payments = @order.payments.where(status: "completed").order(:created_at)
        return if payments.none?

        doc.text(I18n.t("printing.receipt.payments"))
        payments.each do |payment|
          label = I18n.t("payment.methods.#{payment.payment_method}", default: payment.payment_method.humanize)
          doc.row("  #{label}", format_money(payment.amount_cents), bold_label: true)
        end
      end

      # A voided order's receipt (printed by Orders::VoidService): a big VOIDED
      # banner under the header, then why and by whom, so nobody reads it as a sale.
      def compose_void_banner(doc)
        void_event = @order.order_events.where(event_type: "void").order(:created_at).last
        doc.blank
        doc.align(:center)
        doc.bold
        doc.double_height
        doc.text(I18n.t("printing.receipt.voided"))
        doc.double_height(false)
        if void_event&.description.present?
          doc.text(I18n.t("printing.receipt.void_reason", reason: void_event.description))
        end
        doc.text(I18n.t("printing.receipt.voided_by", name: void_event.user.name)) if void_event&.user&.name.present?
        doc.bold(false)
        doc.text(I18n.l((void_event&.created_at || Time.current), format: :ticket))
        doc.rule
      end

      # What went back to the customer. Refunded payments drop out of the payments
      # list above (only completed ones show), so the amount is said here instead.
      def compose_refunded(doc)
        refunded = @order.payments.sum(:refunded_amount_cents) - driver_fee_not_refunded_cents
        return unless refunded.positive?

        doc.row(I18n.t("printing.receipt.refunded"), format_money(refunded), bold_label: true, bold_value: true)
      end

      # On a voided cash delivery the payment is refunded whole, which keeps the drawer
      # right, but the driver kept the fee and is handed back only the rest.
      def driver_fee_not_refunded_cents
        return 0 unless @order.cancelled? && @order.delivery_fee_drawer_session_id

        cash = @order.payments.where(payment_method: "cash", cash_drawer_session_id: @order.delivery_fee_drawer_session_id)
                     .sum(:refunded_amount_cents)
        [@order.standard_delivery_fee_cents, cash].min
      end

      def compose_change(doc)
        cash_payments = @order.payments.where(payment_method: "cash", status: "completed")
        return unless cash_payments.one?

        change = cash_payments.first.amount_cents - @order.total_cents
        return unless change.positive?

        doc.row(I18n.t("printing.receipt.change"), format_money(change))
      end
    end
  end
end
