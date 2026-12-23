# frozen_string_literal: true

module Whatsapp
  # Meta's WhatsApp Cloud API, directly (no provider in between). One job: send
  # the approved "authentication" template (the sign-in code, with its
  # copy-code button). Meta writes the message text; we fill in the code.
  #
  # Docs (2026): developers.facebook.com/docs/whatsapp/cloud-api —
  # Messages API, Authentication templates (copy code button).
  class CloudApi
    GRAPH_URL = "https://graph.facebook.com"
    TIMEOUT = 15

    def self.graph_version = ENV.fetch("WHATSAPP_GRAPH_VERSION", "v22.0")

    # phone_number_id / access_token / template: the sender's (own or shared).
    def initialize(phone_number_id:, access_token:, template:)
      @phone_number_id = phone_number_id
      @access_token = access_token
      @template = template
    end

    # phone: local Egyptian mobile ("01012345678"). Returns Meta's message id.
    def send_auth_code(phone:, code:, locale:)
      body = self.class.auth_code_body(phone: phone, code: code, locale: locale, template: @template)
      parsed = post("/#{self.class.graph_version}/#{@phone_number_id}/messages", body)
      id = parsed.dig("messages", 0, "id")
      raise Error, "WhatsApp returned no message id" if id.blank?

      id
    end

    def self.auth_code_body(phone:, code:, locale:, template:)
      {
        messaging_product: "whatsapp",
        recipient_type: "individual",
        to: international(phone),
        type: "template",
        template: {
          name: template,
          language: { code: locale.to_s == "en" ? "en" : "ar" },
          components: [
            { type: "body", parameters: [{ type: "text", text: code }] },
            { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: code }] }
          ]
        }
      }
    end

    # "01012345678" -> "201012345678" (country code, no "+").
    def self.international(phone) = "20#{phone.to_s.delete_prefix('0')}"

    private

    def post(path, body)
      response = HTTParty.post("#{GRAPH_URL}#{path}", body: body.to_json, timeout: TIMEOUT,
                               headers: { "Content-Type" => "application/json", "Accept" => "application/json",
                                          "Authorization" => "Bearer #{@access_token}" })
      parsed = response.parsed_response
      parsed = {} unless parsed.is_a?(Hash)
      return parsed if response.success?

      raise Error, "WhatsApp send failed (HTTP #{response.code}): #{error_text(parsed, response)}"
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED, OpenSSL::SSL::SSLError => e
      raise Error, "WhatsApp unreachable: #{e.class}"
    end

    def error_text(parsed, response)
      error = parsed["error"].is_a?(Hash) ? parsed["error"] : {}
      [error["code"], error["message"]].compact.join(" ").presence&.first(300) || response.body.to_s.first(300)
    end
  end
end
