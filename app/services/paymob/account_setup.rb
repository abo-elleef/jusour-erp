# frozen_string_literal: true

module Paymob
  # Saves the company's Paymob settings and keeps its card payment method in
  # step: a Sales::PaymentMethod "Card (Paymob)" (gateway paymob, settles on
  # confirm, no proof) whose treasury holds Paymob's money until payout. The
  # owner picks that treasury, or leaves it blank to get a new "Paymob" one.
  #
  # A key field left blank keeps the stored key, so the form never has to show
  # (or re-send) a secret.
  class AccountSetup
    KEYS = %i[secret_key public_key api_key hmac_secret].freeze
    METHOD_NAME = "Card (Paymob)"
    TREASURY_NAME = "Paymob"

    def self.call(...) = new(...).call

    def initialize(account:, params:)
      @account = account
      @params = params.to_h.with_indifferent_access
    end

    def call
      @account.assign_attributes(@params.slice(:mode, :card_integration_id, :enabled))
      KEYS.each do |key|
        value = @params[key].to_s.strip
        @account.public_send(:"#{key}=", value) if value.present?
      end

      ActiveRecord::Base.transaction do
        @account.sales_payment_method = payment_method
        raise ActiveRecord::Rollback unless @account.save
      end
      @account.errors.empty? && @account.persisted?
    end

    private

    def payment_method
      method = @account.sales_payment_method ||
               ::Sales::PaymentMethod.find_by(gateway: "paymob") ||
               ::Sales::PaymentMethod.new(name: METHOD_NAME, gateway: "paymob")
      method.assign_attributes(treasury: treasury_for(method), active: true, requires_approval: false,
                               requires_proof_image: false, storefront_enabled: false)
      method.save!
      method
    end

    def treasury_for(method)
      chosen = Treasury.active.find_by(id: @params[:treasury_id]) if @params[:treasury_id].present?
      chosen || method.treasury || Treasury.find_by(name: TREASURY_NAME) ||
        Treasury.create!(name: TREASURY_NAME, treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0)
    end
  end
end
