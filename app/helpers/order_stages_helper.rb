# frozen_string_literal: true

module OrderStagesHelper
  # 45 -> "< 1 min", 750 -> "13 min", 4_020 -> "1 h 7 min". nil -> "—".
  def stage_duration(seconds)
    return "—" if seconds.nil?
    return t("order.duration.under_minute") if seconds < 60

    hours, minutes = (seconds / 60.0).round.divmod(60)
    hours.zero? ? t("order.duration.minutes", minutes: minutes) : t("order.duration.hours", hours: hours, minutes: minutes)
  end
end
