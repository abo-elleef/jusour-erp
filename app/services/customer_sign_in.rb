# frozen_string_literal: true

# Public-menu customers proving their phone with a WhatsApp code, and the
# browser being remembered after (docs/plans/whatsapp-customer-sign-in.md).
# RequestCode sends, VerifyCode checks; CurrentMenuCustomer reads the cookie.
module CustomerSignIn
  module_function

  # Whether the menu offers sign-in, and who would send the code.
  def sender_for(company)
    return nil unless Current.set(company: company) { Setting.customer_sign_in? }

    Whatsapp::Sender.for(company)
  end

  def offered?(company) = sender_for(company).present?

  # The raw code travels to SendCodeJob encrypted, so it isn't readable in the
  # job queue (only its digest is stored in the database).
  def seal(code)
    encryptor.encrypt_and_sign(code, expires_in: CustomerPhoneCode::TTL, purpose: :customer_sign_in)
  end

  def unseal(sealed)
    encryptor.decrypt_and_verify(sealed, purpose: :customer_sign_in)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    nil
  end

  def encryptor
    key = Rails.application.key_generator.generate_key("customer_sign_in_code", ActiveSupport::MessageEncryptor.key_len)
    ActiveSupport::MessageEncryptor.new(key)
  end
end
