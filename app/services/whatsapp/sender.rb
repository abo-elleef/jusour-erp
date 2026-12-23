# frozen_string_literal: true

module Whatsapp
  # Who sends a company's sign-in codes (docs/plans/whatsapp-customer-sign-in.md,
  # "SaaS approach"):
  #
  #   own    — the company's own WhatsappAccount, when ready (SAQR: stage 1)
  #   shared — Jusour's shared number, from ENV, when set (stage 2)
  #   fake   — development and test only, when neither exists: the code goes to
  #            the log (FakeSender), so the flow can be tried locally
  #   nil    — none: sign-in isn't offered
  class Sender
    attr_reader :kind, :display_name

    SHARED_ENV = %w[WHATSAPP_PHONE_NUMBER_ID WHATSAPP_ACCESS_TOKEN].freeze
    # The shared number's chat name, shown on the code screen ("from Jusour").
    SHARED_NAME = "Jusour"

    def self.for(company)
      account = WhatsappAccount.unscoped_by_company.find_by(company_id: company.id)
      return new(:own, account.display_name.presence || company.name, account: account) if account&.ready?
      return new(:shared, SHARED_NAME) if shared_configured?
      return new(:fake, company.name) if Rails.env.local?

      nil
    end

    def self.shared_configured? = SHARED_ENV.all? { |key| ENV[key].present? }

    def initialize(kind, display_name, account: nil)
      @kind = kind
      @display_name = display_name
      @account = account
    end

    def own? = kind == :own
    def shared? = kind == :shared

    # Returns Meta's message id (or a fake one).
    def send_auth_code(phone:, code:, locale:)
      client.send_auth_code(phone: phone, code: code, locale: locale)
    end

    private

    def client
      case kind
      when :own
        CloudApi.new(phone_number_id: @account.phone_number_id, access_token: @account.access_token,
                     template: @account.auth_template_name)
      when :shared
        CloudApi.new(phone_number_id: ENV.fetch("WHATSAPP_PHONE_NUMBER_ID"), access_token: ENV.fetch("WHATSAPP_ACCESS_TOKEN"),
                     template: ENV.fetch("WHATSAPP_AUTH_TEMPLATE", "customer_login_code"))
      else
        FakeSender.new
      end
    end
  end
end
