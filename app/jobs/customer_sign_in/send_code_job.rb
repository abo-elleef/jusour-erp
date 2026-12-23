# frozen_string_literal: true

module CustomerSignIn
  # Sends one code row's code on WhatsApp. Not retried: the code lives 10
  # minutes and the customer can press Resend. A failure is kept on the row
  # (send_error) and in the log; the customer only sees "didn't arrive?".
  class SendCodeJob < ApplicationJob
    queue_as :default

    def perform(code_id, sealed_code)
      row = CustomerPhoneCode.unscoped_by_company.find_by(id: code_id)
      return if row.nil? || row.sent_at || row.consumed_at

      code = CustomerSignIn.unseal(sealed_code)
      return if code.nil?

      sender = Whatsapp::Sender.for(row.company)
      raise Whatsapp::Error, "no WhatsApp sender for company #{row.company_id}" unless sender

      message_id = sender.send_auth_code(phone: row.phone, code: code, locale: row.locale)
      row.update_columns(sent_at: Time.current, whatsapp_message_id: message_id, send_error: nil, updated_at: Time.current)
    rescue Whatsapp::Error => e
      Rails.logger.warn("[customer_sign_in] code #{code_id} not sent: #{e.message}")
      row&.update_columns(send_error: e.message.first(250), updated_at: Time.current)
    end
  end
end
