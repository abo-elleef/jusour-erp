# frozen_string_literal: true

class Notification < ApplicationRecord
  include Tenantable

  self.inheritance_column = :_type_disabled

  belongs_to :recipient, polymorphic: true

  # Who gets the stock, supplier, drawer and overtime alerts: all these
  # roles get the same ones (Accounting::NotifyService, Inventory::NotifyService).
  MANAGER_ALERT_ROLES = %w[owner super_manager manager sub_manager accountant].freeze

  def self.manager_recipients
    User.where(role: MANAGER_ALERT_ROLES)
  end

  scope :unread, -> { where(read_at: nil) }
  scope :recent, -> { order(created_at: :desc) }

  # Live push to the recipient's open tabs. After commit, so a notification
  # created inside a transaction that rolls back never pops up.
  after_create_commit -> { push_live(popup: true) }
  after_create_commit :push_to_devices
  after_update_commit -> { push_live(popup: false) }, if: :saved_change_to_read_at?

  # How the app sends a notification. Returns nil, creating nothing, when the
  # company turned this kind off (Notifications::Levels "none"). Use this, never
  # create!, so the owner's choice always holds.
  def self.deliver!(company:, params:, **attributes)
    return unless Notifications::Levels.enabled?(params.with_indifferent_access[:message_key], company: company)

    create!(company: company, params: params, **attributes)
  end

  # update_all (mark all read) skips callbacks; callers use this afterwards.
  def self.refresh_badge_for(user)
    Notifications::BroadcastJob.perform_later(user.id) if user.is_a?(User)
  end

  def message
    params["message"] || params[:message]
  end

  def ingredient
    id = params["ingredient_id"] || params[:ingredient_id]
    Ingredient.find_by(id: id) if id.present?
  end

  def customer_invoice
    id = params["customer_invoice_id"] || params[:customer_invoice_id]
    CustomerInvoice.find_by(id: id) if id.present?
  end

  def unread?
    read_at.nil?
  end

  def mark_as_read!
    update!(read_at: Time.current)
  end

  # Where "Open" on a popup goes: the record the notification is about, else
  # the notifications list.
  def target_path
    helpers = Rails.application.routes.url_helpers
    p = (params || {}).with_indifferent_access
    mp = (p[:message_params] || {}).with_indifferent_access
    # Kinds that store their own in-app path (ActivityComments::NotifyService).
    if p[:path].to_s.start_with?("/admin/")
      p[:path]
    elsif (id = p[:customer_invoice_id] || mp[:customer_invoice_id]).present?
      helpers.admin_sales_customer_invoice_path(id)
    elsif (id = p[:ticket_id] || mp[:ticket_id]).present?
      helpers.admin_sales_ticket_path(id)
    elsif (id = p[:lead_id] || mp[:lead_id]).present?
      helpers.admin_sales_lead_path(id)
    elsif (id = mp[:cash_drawer_session_id]).present?
      helpers.admin_accounting_cash_drawer_path(id)
    elsif %w[staff_handover_to_you staff_work_moved_to_you].include?(p[:message_key])
      helpers.admin_customers_path
    elsif (id = mp[:vendor_invoice_id]).present?
      helpers.admin_inventory_vendor_invoice_path(id)
    elsif (id = p[:ingredient_id] || mp[:ingredient_id]).present?
      helpers.admin_inventory_ingredient_path(id)
    else
      helpers.admin_notifications_path
    end
  end

  private

  def push_live(popup:)
    return unless recipient_type == "User"

    Notifications::BroadcastJob.perform_later(recipient_id, id, popup: popup)
  end

  # Phones and browsers the recipient turned push on for (Notifications::PushJob).
  # Checked here so notifications for everyone else queue no extra job.
  def push_to_devices
    return unless recipient_type == "User"
    return unless PushSubscription.unscoped_by_company.exists?(user_id: recipient_id)

    Notifications::PushJob.perform_later(id)
  end
end
