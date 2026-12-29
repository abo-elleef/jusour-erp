# frozen_string_literal: true

module Public
  # Public-menu sign-in by WhatsApp code (docs/plans/whatsapp-customer-sign-in.md,
  # journey steps 3–5 and 8). Never in the way of ordering: every screen has
  # "carry on as guest".
  #
  #   new        phone screen (from the menu header's Sign in)
  #   send_code  sends a code: the typed phone, or the phone of an order the
  #              customer just sent (the status page card), so that number never
  #              sits in the page
  #   code       code screen, for the phone waiting in the pending cookie
  #   verify     checks the code; signs the browser in and goes back
  #   destroy    signs this browser out
  #
  # Between send_code and verify the phone waits in a short signed cookie
  # (never the URL, never the Rails session).
  class CustomerSignInsController < ApplicationController
    include PublicMenuScoped
    include HiddenFromSearch

    PENDING_TTL = 15.minutes

    before_action :require_sign_in_offered

    def new
      @return_to = safe_return_to(params[:return_to])
    end

    def send_code
      pending = read_pending if params[:resend].present?
      phone, name, order_token = pending ? pending.values_at("phone", "name", "order_token") : phone_name_and_order
      return_to = pending ? pending["return_to"] : safe_return_to(params[:return_to])
      result = CustomerSignIn::RequestCode.call(company: @company, phone: phone, ip: request.remote_ip,
                                                user_agent: request.user_agent, locale: I18n.locale)
      if result.ok? || result.error == :too_soon
        write_pending(phone: result.phone, name: name, return_to: return_to, order_token: order_token)
        redirect_to public_customer_sign_in_code_form_path(company_slug: @company.slug)
      else
        @return_to = return_to
        @phone = params[:phone]
        @error = t("public.customer_sign_in.errors.#{result.error}")
        render :new, status: :unprocessable_content
      end
    end

    def code
      @pending = read_pending
      return redirect_to(public_customer_sign_in_path(company_slug: @company.slug)) unless @pending

      load_code_screen
    end

    def verify
      @pending = read_pending
      return redirect_to(public_customer_sign_in_path(company_slug: @company.slug)) unless @pending

      result = CustomerSignIn::VerifyCode.call(company: @company, phone: @pending["phone"], code: params[:code],
                                               name: @pending["name"], user_agent: request.user_agent,
                                               order_token: @pending["order_token"])
      if result.ok?
        sign_in_menu_customer!(result.token)
        clear_pending
        flash[:notice] = t("public.customer_sign_in.signed_in")
        redirect_to @pending["return_to"]
      else
        load_code_screen
        @error = t("public.customer_sign_in.errors.#{result.error}", count: result.attempts_left.to_i)
        render :code, status: :unprocessable_content
      end
    end

    def destroy
      sign_out_menu_customer!
      redirect_to safe_return_to(params[:return_to])
    end

    private

    def require_sign_in_offered
      return if menu_sign_in_offered?

      redirect_to menu_home_path
    end

    # The status page card posts the order's token, not its phone. The token
    # rides along so verify can mark that order's phone verified.
    def phone_name_and_order
      if params[:order_token].present?
        order = OnlineOrderRequest.find_by(token: params[:order_token].to_s)
        return [order.phone, order.customer_name, order.token] if order
      end
      [params[:phone].to_s, nil, nil]
    end

    def load_code_screen
      @sender_name = CustomerSignIn.sender_for(@company)&.display_name || @company.name
      last = CustomerPhoneCode.where(phone: @pending["phone"]).order(created_at: :desc).first
      @retry_in = last ? [(last.created_at + CustomerSignIn::RequestCode::RESEND_AFTER - Time.current).ceil, 0].max : 0
    end

    # Only a page of this company's menu; anything else goes to its menu list.
    def safe_return_to(path)
      path = path.to_s
      prefix = "/m/#{@company.slug}"
      # "/" or "/<branch>" on the restaurant's own domain.
      return path if own_menu_domain? && path.match?(%r{\A/[a-z0-9-]*\z})
      return path if (path == prefix || path.start_with?("#{prefix}/")) && !path.include?("//") && !path.include?("sign-in")

      menu_home_path
    end

    def pending_cookie = menu_cookie_name("jusour_sign_in_#{@company.id.delete('-').first(12)}")

    def write_pending(phone:, name:, return_to:, order_token: nil)
      cookies.signed[pending_cookie] = {
        value: { "phone" => phone, "name" => name, "return_to" => return_to, "order_token" => order_token }.compact.to_json,
        expires: PENDING_TTL.from_now, httponly: true, secure: Rails.env.production?, same_site: :lax,
        path: menu_cookie_path
      }
    end

    def read_pending
      raw = cookies.signed[pending_cookie]
      data = raw.present? ? JSON.parse(raw) : nil
      data if data.is_a?(Hash) && data["phone"].present?
    rescue JSON::ParserError
      nil
    end

    def clear_pending
      cookies.delete(pending_cookie, path: menu_cookie_path)
    end
  end
end
