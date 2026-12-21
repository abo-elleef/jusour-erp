# frozen_string_literal: true

module MenuVisits
  # Where a visit came from, as one of MenuVisit::SOURCES. A tag on the link wins
  # (?src=qr on a printed QR code, or utm_source), then the site that linked here,
  # then the app whose built-in browser is open (Facebook and Instagram often send
  # no referrer).
  module Source
    TAGS = {
      "facebook" => %w[facebook fb], "instagram" => %w[instagram ig], "whatsapp" => %w[whatsapp wa],
      "tiktok" => %w[tiktok], "google" => %w[google], "qr" => %w[qr],
      "app" => [MenuApp::SOURCE_TAG] # opened from the phone's home screen
    }.freeze
    HOSTS = {
      "facebook" => /(\A|\.)(facebook\.com|fb\.com|fb\.me|messenger\.com)\z/,
      "instagram" => /(\A|\.)instagram\.com\z/,
      "whatsapp" => /(\A|\.)(whatsapp\.com|wa\.me)\z/,
      "tiktok" => /(\A|\.)tiktok\.com\z/,
      "google" => /(\A|\.)google\.[a-z.]+\z/
    }.freeze
    APPS = { "instagram" => /Instagram/, "facebook" => /FBAN|FBAV|FB_IAB/, "tiktok" => /musical_ly|BytedanceWebview|TikTok/i }.freeze

    module_function

    # own_host: the menu's own address; moving between our pages is not a source.
    def call(tag: nil, referrer: nil, user_agent: nil, own_host: nil)
      tag = tag.to_s.strip.downcase
      host = referrer_host(referrer)
      host = nil if host == own_host
      app = APPS.find { |_, pattern| user_agent.to_s.match?(pattern) }&.first
      return TAGS.find { |_, names| names.include?(tag) }&.first || "other" if tag.present?

      (host && HOSTS.find { |_, pattern| host.match?(pattern) }&.first) || app || (host ? "other" : "direct")
    end

    def referrer_host(referrer)
      URI.parse(referrer.to_s).host&.downcase
    rescue URI::InvalidURIError
      nil
    end
  end
end
