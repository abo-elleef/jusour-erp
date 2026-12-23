# frozen_string_literal: true

# A QR code poster printed from the browser: one A4 poster, or two A5 copies on
# one A4 sheet to cut in half, because most of our clients only have an A4 printer.
module PrintableQrPoster
  POSTER_SIZES = %w[a4 a5].freeze

  # Marks a visit that came from the printed code (see MenuVisits::Source).
  # Printed codes cannot be changed later, so every one carries it.
  SOURCE_TAG = "qr"

  private

  # `kind` picks the wording: :menu or :website.
  def render_qr_poster(url:, kind:, logo: nil, subtitle: nil)
    @poster_size = params[:size].presence_in(POSTER_SIZES) || "a4"
    @poster = { url: url, scan_url: tagged(url), kind: kind, logo: logo, subtitle: subtitle }
    render "admin/print/qr_poster", layout: "print_poster"
  end

  # A bare domain gets its "/" first: some scanner apps cut "acme.com?src=qr" short.
  def tagged(url)
    uri = URI.parse(url)
    uri.path = "/" if uri.path.blank?
    uri.query = { src: SOURCE_TAG }.to_query
    uri.to_s
  end

  # Where the app answers for customers, whichever address staff opened it on.
  def public_host_options
    host = ENV["APP_HOST"].presence if Rails.env.production?
    host ? { host: host, protocol: "https", port: nil } : {}
  end
end
