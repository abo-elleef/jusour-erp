# frozen_string_literal: true

module ErrorsHelper
  def error_user_text(details)
    return t("errors.page.signed_out") unless details[:user]

    [details[:user].name, details[:company]&.name].compact.join(" · ")
  end

  def error_time_text(at)
    "#{at.in_time_zone('Cairo').strftime('%Y-%m-%d %H:%M:%S')} Cairo (#{at.utc.strftime('%H:%M:%S')} UTC)"
  end
end
