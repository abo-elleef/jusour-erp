# frozen_string_literal: true

module Whatsapp
  # Development/test stand-in for CloudApi (Whatsapp::Sender kind :fake): the code
  # goes to the Rails log and to tmp/whatsapp_codes.log, so a local browser check
  # can read it. Never used in production.
  class FakeSender
    LOG_PATH = Rails.root.join("tmp/whatsapp_codes.log")

    def send_auth_code(phone:, code:, locale:)
      line = "#{Time.current.iso8601} #{phone} #{code} (#{locale})"
      Rails.logger.info("[whatsapp:fake] #{line}")
      File.open(LOG_PATH, "a") { |f| f.puts(line) } unless Rails.env.test?
      "fake.#{SecureRandom.hex(8)}"
    end
  end
end
