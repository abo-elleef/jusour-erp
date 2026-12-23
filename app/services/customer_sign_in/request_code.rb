# frozen_string_literal: true

module CustomerSignIn
  # Sends a 6-digit sign-in code to a phone on WhatsApp, for the public menu
  # (docs/plans/whatsapp-customer-sign-in.md, journey step 4).
  #
  # Each code costs the sender money, so every request passes the limits
  # below first, counted from customer_phone_codes like
  # OnlineOrders::SubmitService counts requests. The send itself runs in
  # SendCodeJob so a slow Meta call never holds the page.
  #
  # A blocked customer gets the same answer as everyone else and no message,
  # so a block isn't revealed.
  class RequestCode
    RESEND_AFTER = 60.seconds
    MAX_PER_PHONE_PER_DAY = 5
    MAX_PER_IP_PER_HOUR = 10
    MAX_PER_COMPANY_PER_DAY = 500
    # Fair use of Jusour's shared number, per company and calendar month.
    MAX_SHARED_PER_MONTH = 3_000

    Result = Struct.new(:error, :phone, :sender_name, :retry_in, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...)
      new(...).call
    end

    def initialize(company:, phone:, ip: nil, user_agent: nil, locale: I18n.locale, now: Time.current)
      @company = company
      @raw_phone = phone
      @ip = ip
      @user_agent = user_agent.to_s.first(255)
      @locale = locale.to_s
      @now = now
    end

    def call
      sender = CustomerSignIn.sender_for(@company)
      return fail(:unavailable) unless sender

      @phone = Phones::EgyptianMobile.normalize(@raw_phone)
      return fail(:invalid_phone) unless @phone

      codes = CustomerPhoneCode.unscoped_by_company.where(company_id: @company.id)
      last = codes.where(phone: @phone).order(created_at: :desc).first
      if last && last.created_at > @now - RESEND_AFTER
        return fail(:too_soon, sender, retry_in: (last.created_at + RESEND_AFTER - @now).ceil)
      end
      return fail(:too_many, sender) if codes.where(phone: @phone).since(@now - 1.day).count >= MAX_PER_PHONE_PER_DAY
      return fail(:too_many, sender) if @ip.present? && codes.where(ip: @ip).since(@now - 1.hour).count >= MAX_PER_IP_PER_HOUR
      return fail(:busy, sender) if codes.since(@now - 1.day).count >= MAX_PER_COMPANY_PER_DAY
      if sender.shared? && codes.where(sender: "shared").since(@now.beginning_of_month).count >= MAX_SHARED_PER_MONTH
        return fail(:busy, sender)
      end

      return ok(sender) if blocked?

      code = format("%06d", SecureRandom.random_number(1_000_000))
      row = CustomerPhoneCode.create!(
        company: @company, phone: @phone, code_digest: CustomerPhoneCode.digest(code),
        expires_at: @now + CustomerPhoneCode::TTL, sender: sender.kind.to_s,
        locale: @locale, ip: @ip, user_agent: @user_agent.presence, created_at: @now
      )
      SendCodeJob.perform_later(row.id, CustomerSignIn.seal(code))
      ok(sender)
    end

    private

    def blocked?
      Current.set(company: @company) { OnlineOrders::FindOrCreateCustomer.lookup(@phone)&.blocked? }
    end

    def ok(sender) = Result.new(phone: @phone, sender_name: sender.display_name)

    def fail(error, sender = nil, retry_in: nil)
      Result.new(error: error, phone: @phone, sender_name: sender&.display_name, retry_in: retry_in)
    end
  end
end
