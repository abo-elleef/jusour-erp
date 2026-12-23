# frozen_string_literal: true

# The public-menu customer who proved their phone on this browser
# (CustomerSignIn). The cookie holds a CustomerDevice's raw token, signed; it is
# kept apart from the Rails session (that cookie already overflowed once) and
# scoped to the company's menu path, so one restaurant's sign-in never shows at
# another's. Needs @company (PublicMenuScoped sets it).
module CurrentMenuCustomer
  extend ActiveSupport::Concern

  included do
    helper_method :current_menu_customer, :current_menu_device, :menu_sign_in_offered?
  end

  private

  def current_menu_customer
    return @current_menu_customer if defined?(@current_menu_customer)

    @current_menu_customer = find_menu_customer
  end

  # The remembered browser itself; its phone is the one the code proved.
  def current_menu_device
    current_menu_customer && @current_menu_device
  end

  def menu_sign_in_offered?
    return @menu_sign_in_offered if defined?(@menu_sign_in_offered)

    @menu_sign_in_offered = CustomerSignIn.offered?(@company)
  end

  def sign_in_menu_customer!(token)
    write_menu_customer_cookie(token)
    remove_instance_variable(:@current_menu_customer) if defined?(@current_menu_customer)
  end

  def refresh_menu_customer_cookie
    write_menu_customer_cookie(cookies.signed[menu_customer_cookie])
  end

  def write_menu_customer_cookie(token)
    cookies.signed[menu_customer_cookie] = {
      value: token, expires: CustomerDevice::LIFETIME.from_now, httponly: true,
      secure: Rails.env.production?, same_site: :lax, path: menu_customer_cookie_path
    }
  end

  def sign_out_menu_customer!
    CustomerDevice.find_active(cookies.signed[menu_customer_cookie])&.sign_out!
    cookies.delete(menu_customer_cookie, path: menu_customer_cookie_path)
    @current_menu_customer = nil
  end

  def find_menu_customer
    return nil unless menu_sign_in_offered?

    device = CustomerDevice.find_active(cookies.signed[menu_customer_cookie])
    return nil unless device && device.company_id == @company.id

    customer = device.customer
    return nil if customer.nil? || customer.blocked? || customer.deleted?

    # The cookie's own expiry moves with the device's.
    refresh_menu_customer_cookie if device.touch_if_due!
    @current_menu_device = device
    customer
  end

  def menu_customer_cookie = "jusour_customer_#{@company.id.delete('-').first(12)}"

  def menu_customer_cookie_path = "/m/#{@company.slug}"
end
