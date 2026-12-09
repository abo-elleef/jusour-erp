# frozen_string_literal: true

class PosController < ApplicationController
  include PosLocationScoped
  include OpenDrawerGate
  include AbandonedCartCleanup
  include PosCart
  include BranchOrderPins

  layout "pos"

  include FeatureGated

  before_action { require_feature!(:menu) }
  before_action :require_cashier!
  before_action :set_order, except: %i[new_order submit set_location set_workstation]
  before_action :ensure_order_persisted!, only: %i[update_fulfillment update_notes attach_customer pickup_customer apply_coupon manager_discount split merge]
  before_action :no_cache, only: :index

  def index
    authorize @order, :show?
    sync_order_location!
    @order.recalculate_totals! if @order.persisted?
    load_pos_menu
    @open_orders = Order.open_drafts.without_empty_drafts.where(user: current_user).order(created_at: :desc).limit(10)
    @open_cash_session = current_user.open_cash_drawer_session
    @staff_users = User.active.order(:name)
    @upsell_settings = UpsellSettings.current
    @upsell_rules = @upsell_settings.enabled?(:pos) ? UpsellRule.pos_payload(@order.location || current_pos_location) : []
  end

  def new_order
    authorize Order, :create?
    discard_abandoned_cart!
    session.delete(:current_order_id)
    session.delete(:pending_order_params)
    redirect_to pos_path, status: :see_other
  end

  def apply_coupon
    authorize @order, :update?
    Discounts::ApplyDiscountService.call(order: @order, code: params[:code])
    redirect_to pos_path, notice: t("flash.pos.coupon_applied")
  rescue Discounts::ApplyDiscountService::InvalidDiscount => e
    redirect_to pos_path, alert: e.message
  end

  def manager_discount
    authorize @order, :update?
    pin = params[:pin].presence || ENV.fetch("MANAGER_PIN", "1234")
    manager = User.active.where(role: %w[owner manager]).find { |u| u.authenticate_pin(pin) }
    env_fallback = pin == ENV.fetch("MANAGER_PIN", "1234") && current_user.admin_access?
    unless manager || env_fallback
      return redirect_to pos_path, alert: t("flash.pos.invalid_manager_pin")
    end

    Discounts::ApplyDiscountService.call(
      order: @order,
      manager_override_cents: params[:amount_cents].to_i,
      description: "Manager Override"
    )
    redirect_to pos_path, notice: t("flash.pos.discount_applied")
  end

  def redeem_points
    authorize @order, :update?
    Loyalty::RedeemPointsService.call(order: @order)
    redirect_to pos_path, notice: t("flash.pos.points_redeemed")
  rescue Loyalty::RedeemPointsService::InsufficientPoints => e
    redirect_to pos_path, alert: e.message
  end

  def set_location
    location = @pos_locations.find { |loc| loc.id == params[:location_id] }
    unless location
      redirect_to pos_path, alert: t("flash.pos.invalid_location"), status: :see_other
      return
    end

    remember_pos_location!(location)
    session.delete(:pos_workstation_id)
    if (order = current_draft_order) && order.location_id != location.id
      session.delete(:current_order_id)
    end
    redirect_to pos_path, notice: t("flash.pos.location_changed", name: location.name), status: :see_other
  end

  def set_workstation
    workstation = @pos_workstations.find { |ws| ws.id == params[:workstation_id] }
    unless workstation
      redirect_to pos_path, alert: t("flash.pos.invalid_workstation"), status: :see_other
      return
    end

    remember_pos_workstation!(workstation)
    sync_draft_order_workstation!(workstation)
    redirect_to pos_path, notice: t("flash.pos.workstation_changed", name: workstation.name), status: :see_other
  end

  # Place order (or, for an order a manager unlocked, place it again): prints the
  # receipt and every station ticket, locks the items and clears the register.
  def submit
    order = current_draft_order
    return redirect_to pos_path, alert: t("flash.pos.no_active_order"), status: :see_other unless order
    if order.order_items.empty?
      return redirect_to pos_path, alert: t("pos.cart.empty"), status: :see_other
    end

    authorize order, :submit?
    # A delivery order placed with no fee yet asks for one (and its area) on the way out.
    if (fee_error = apply_picked_delivery_area(order) || apply_typed_delivery_fee(order))
      return redirect_to pos_path, alert: fee_error, status: :see_other
    end
    replacing = order.editing_placed?
    # Add-only branches: taking off something already placed needs the edit PIN here.
    if replacing && (pin_error = order.with_lock { reduce_pin_error(order) })
      return redirect_to pos_path, alert: pin_error, status: :see_other
    end
    if replacing && order.edit_reduces_items?
      AuditLogEntry.record!(action: "order.reduce_with_pin", record: order, user: current_user,
                            changes_snapshot: { "baseline" => order.edit_baseline, "updated" => order.edit_basket_snapshot })
    end
    Orders::PlaceService.call(order, user: current_user)
    session.delete(:current_order_id)
    notice = replacing ? t("flash.pos.order_replaced", number: order.order_number) : t("flash.pos.order_placed", number: order.order_number)
    redirect_to pos_path, notice: notice, status: :see_other
  rescue Orders::SubmitService::InvalidFulfillment => e
    redirect_to pos_path, alert: e.message, status: :see_other
  end

  def update_notes
    authorize @order, :update?
    @order.update!(notes: params[:notes].to_s.strip.presence)
    respond_to do |format|
      format.turbo_stream
      format.html { redirect_to pos_path }
    end
  end

  def update_fulfillment
    authorize @order, :update?

    attrs = fulfillment_params.to_h
    # Never persist a delivery address without a customer
    attrs[:delivery_address] = nil if @order.customer.blank?

    if @order.update(attrs)
      # When switching to delivery with a customer who has a default address,
      # prefill the delivery address if not already set
      if @order.delivery? && @order.customer.present? && @order.delivery_address.blank?
        apply_customer_default_delivery_address!(@order.customer)
        @order.reload
      end
      @fulfillment_error = apply_typed_delivery_fee(@order)
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to pos_path }
      end
    else
      @fulfillment_error = @order.errors.full_messages.to_sentence
      @order.restore_attributes # show the table the order really has, not the rejected one
      respond_to do |format|
        format.turbo_stream { render :update_fulfillment, status: :unprocessable_entity }
        format.html { redirect_to pos_path, alert: @order.errors.full_messages.to_sentence }
      end
    end
  end

  def attach_customer
    authorize @order, :update?

    if params[:clear].present?
      previous = @order.customer
      @order.update!(customer: nil, delivery_address: nil)
      drop_customer_standing_note!(previous)
      return respond_to_customer_attach
    end

    if params[:customer_id].present?
      customer = Customer.find(params[:customer_id])
      @order.update!(customer: customer)
      apply_customer_defaults!(customer)
      return respond_to_customer_attach
    end

    attrs = customer_params
    if customer_contact_blank?(attrs)
      return redirect_to pos_path, alert: t("flash.pos.customer_required")
    end

    customer = find_or_create_customer(attrs)
    if customer.persisted? && customer.errors.empty?
      @order.update!(customer: customer)
      apply_customer_defaults!(customer)
      respond_to_customer_attach
    else
      @customer_form_errors = customer.errors
      respond_to_customer_attach(status: :unprocessable_entity)
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to pos_path, alert: t("flash.pos.customer_not_found")
  end

  # The pickup phone popup (pos/_pickup_customer_dialog): the cashier either types
  # the customer's phone (matched, or a new customer made from it) or skips with a
  # reason, then carries straight on to what they pressed: place the order (F8) or
  # take the payment (F9, reopened on the register through ?open_payment=1).
  def pickup_customer
    authorize @order, :update?

    if params[:skip_reason].present?
      unless Order::CUSTOMER_SKIP_REASONS.include?(params[:skip_reason])
        return redirect_to pos_path, alert: t("flash.pos.pickup_skip_reason_invalid"), status: :see_other
      end

      @order.update!(customer_skip_reason: params[:skip_reason])
    else
      customer = if params[:customer_id].present?
                   # Picked from the search list under the phone field.
                   Customer.find_by(id: params[:customer_id])
                 else
                   phone = params[:phone].to_s.gsub(/[\s-]+/, "")
                   # The field also searches by name; a name is never a new
                   # customer's phone.
                   unless phone.match?(/\A\+?\d{8,15}\z/)
                     return redirect_to pos_path, alert: t("flash.pos.pickup_phone_required"), status: :see_other
                   end

                   find_or_create_customer(phone: phone, name: params[:name])
                 end
      return redirect_to pos_path, alert: t("flash.pos.customer_not_found"), status: :see_other if customer.nil?
      unless customer.persisted? && customer.errors.empty?
        return redirect_to pos_path, alert: customer.errors.full_messages.to_sentence, status: :see_other
      end

      # The popup prefills an existing customer's name; a typed name only fills
      # one the customer does not have yet (it never renames a known customer).
      name = params[:name].to_s.strip
      customer.update(name: name) if customer.name.blank? && name.present?

      @order.update!(customer: customer)
      apply_customer_defaults!(customer)
    end

    return submit if params[:next] == "place"

    redirect_to pos_path(open_payment: 1), status: :see_other
  end

  def split
    authorize @order, :split?
    new_order = Orders::CreateService.call(
      user: current_user,
      customer: @order.customer,
      location: @order.location,
      order_type: @order.order_type,
      table_number: @order.table_number,
      delivery_address: @order.delivery_address
    )
    item_ids = params[:order_item_ids] || []
    @order.order_items.where(id: item_ids).update_all(order_id: new_order.id)
    @order.recalculate_totals!
    new_order.recalculate_totals!
    session[:current_order_id] = new_order.id
    redirect_to pos_path, notice: t("flash.pos.order_split")
  end

  def merge
    authorize @order, :merge?
    other = Order.open_drafts.find(params[:other_order_id])
    other.order_items.update_all(order_id: @order.id)
    other.destroy
    @order.recalculate_totals!
    redirect_to pos_path, notice: t("flash.pos.orders_merged")
  end

  private

  def require_cashier!
    return if current_user&.can_access_pos?

    flash[:alert] = t("flash.pos_access")
    redirect_to root_path
  end

  def set_order
    @order = current_draft_order || build_pending_order!
    @order.recalculate_totals! if @order.persisted?
  end

  def current_draft_order
    pos_cart_order
  end

  def pos_register_render?
    action_name == "index"
  end

  # Persists the pending order if it hasn't been saved yet (e.g. when the cashier
  # changes fulfillment type or attaches a customer before adding any items).
  def ensure_order_persisted!
    return if @order.persisted?
    # Saving the cart is placing the order.
    require_open_drawer_to_order!(location: current_pos_location)
    return if performed?

    pending = session.delete(:pending_order_params) || {}
    @order = Orders::CreateService.call(
      user:             current_user,
      location:         current_pos_location,
      order_type:       pending["order_type"].presence || "pickup",
      table_number:     pending["table_number"],
      delivery_address: pending["delivery_address"]
    )
    session[:current_order_id] = @order.id
    # set_order only totals a saved order, so this new one would reach the views
    # with nil totals (the cart re-render after picking Delivery on an empty cart).
    @order.recalculate_totals!
  end

  # Returns an unsaved Order so nothing hits the DB until the first item is added.
  # Params are stored in the session and materialized by order_items_controller.
  def build_pending_order!
    session[:pending_order_params] = {
      "user_id"          => current_user.id,
      "location_id"      => current_pos_location&.id,
      "workstation_id"   => current_pos_workstation&.id,
      "order_type"       => "pickup",
      "status"           => "draft"
    }
    Order.new(
      user:             current_user,
      location:         current_pos_location,
      workstation:      current_pos_workstation,
      order_type:       "pickup",
      status:           "draft",
      subtotal_cents:   0,
      tax_cents:        0,
      discount_cents:   0,
      tip_cents:        0,
      total_cents:      0
    )
  end

  def sync_order_location!
    return if @pos_location.blank?
    return unless @order.persisted?

    attrs = {}
    attrs[:location] = @pos_location if @order.location_id != @pos_location.id
    if @pos_workstation.present? && @order.workstation_id != @pos_workstation.id
      attrs[:workstation] = @pos_workstation
    end
    @order.update!(attrs) if attrs.any?
  end

  def sync_draft_order_workstation!(workstation)
    order = current_draft_order
    return unless order&.persisted?

    order.update!(workstation: workstation)
  end

  def load_pos_menu
    menu = Menus::ForLocation.call(location: @pos_location, channel: :pos)
    @categories = menu.categories
    @menu_items = menu.menu_items
    @combos = menu.combos
    @promos_by_item_id = menu.promos_by_item_id
    @top_seller_items = Menus::TopSellerRow.call(location: @pos_location, channel: :pos, menu_items: @menu_items)
  end

  def no_cache
    response.headers["Cache-Control"] = "no-store, no-cache, must-revalidate"
    response.headers["Pragma"] = "no-cache"
  end

  def customer_params
    source = params[:customer].presence || params
    source.permit(
      :name, :email, :phone, :phone_secondary, :standing_note,
      addresses_attributes: %i[label address is_default]
    )
  end

  def find_or_create_customer(attrs)
    normalized = normalize_customer_attrs(attrs)
    phone = normalized[:phone]
    phone_secondary = normalized[:phone_secondary]
    email = normalized[:email]
    existing = find_customer_by_contact(phone: phone, phone_secondary: phone_secondary, email: email)
    return existing if existing

    Customer.create(normalized)
  end

  def normalize_customer_attrs(attrs)
    normalized = attrs.to_h.deep_symbolize_keys
    %i[name email phone phone_secondary].each do |key|
      next unless normalized.key?(key)

      normalized[key] = normalized[key].to_s.strip.presence
    end
    normalized
  end

  def customer_contact_blank?(attrs)
    attrs[:email].blank? && attrs[:phone].blank? && attrs[:phone_secondary].blank?
  end

  # Everything attaching a customer should carry onto the order.
  def apply_customer_defaults!(customer)
    apply_customer_default_delivery_address!(customer)
    apply_customer_standing_note!(customer)
  end

  # Seeds the order's note from the customer's standing one. Never overwrites: if
  # the cashier has already typed something, that is about this order and wins.
  def apply_customer_standing_note!(customer)
    return if customer.standing_note.blank?
    return if @order.notes.present?

    @order.update!(notes: customer.standing_note)
  end

  # Only removes the note if it is still verbatim that customer's. Once a cashier
  # has edited it, it is theirs and detaching the customer must not eat it.
  def drop_customer_standing_note!(previous_customer)
    return if previous_customer.blank?
    return if @order.notes.blank?
    return unless @order.notes == previous_customer.standing_note

    @order.update!(notes: nil)
  end

  def apply_customer_default_delivery_address!(customer)
    return unless @order.delivery?

    addr = customer.default_address
    return if addr.blank?

    @order.update!(delivery_address: addr.address) if @order.delivery_address.blank?
  end

  def find_customer_by_contact(phone:, phone_secondary:, email:)
    [phone, phone_secondary].compact_blank.each do |number|
      found = Customer.find_by(phone: number) || Customer.find_by(phone_secondary: number)
      return found if found
    end
    Customer.find_by(email: email) if email.present?
  end

  def respond_to_customer_attach(status: :ok)
    @order.recalculate_totals!
    respond_to do |format|
      format.turbo_stream { render :attach_customer, status: status }
      format.html { redirect_to pos_path }
    end
  end

  def fulfillment_params
    params.permit(:order_type, :table_number, :delivery_address, :delivery_area_id)
  end

  # Saves the delivery area picked in the Place order popup. The fee it filled
  # in arrives as the typed fee. Returns an error message, or nil.
  def apply_picked_delivery_area(order)
    area_id = params[:delivery_area_id].presence
    return nil if area_id.nil? || !order.delivery? || !order.delivery_fee_editable?
    return nil if order.update(delivery_area_id: area_id)

    message = order.errors.full_messages.to_sentence
    order.restore_attributes
    message
  end

  # Saves a delivery fee typed next to the address or in the Place order popup,
  # so the cashier never has to open the payment modal just for the fee.
  # Returns an error message, or nil when there was nothing to do or it saved.
  def apply_typed_delivery_fee(order)
    cents = Order.delivery_fee_cents_from(params[:delivery_fee_pounds])
    return nil if cents.nil? || !order.delivery?
    return t("flash.pos.negative_delivery_fee") if cents.negative?
    return nil if order.apply_delivery_fee!(cents)

    t("flash.pos.delivery_fee_locked")
  end
end
