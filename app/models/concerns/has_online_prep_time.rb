# frozen_string_literal: true

# How long an online order takes to prepare, from–to in minutes. Set for the
# company (CompanySetting) and, when a branch differs, on the Location. Blank on
# both means customers see no expected time. See OnlineOrders::ExpectedTime.
module HasOnlinePrepTime
  extend ActiveSupport::Concern

  MAX_MINUTES = 600

  included do
    validates :online_prep_min_minutes, :online_prep_max_minutes,
              numericality: { only_integer: true, in: 1..MAX_MINUTES, allow_nil: true,
                              message: ->(*) { I18n.t("admin.prep_time.errors.minutes", min: 1, max: MAX_MINUTES) } }
    validate :online_prep_time_is_a_range
  end

  # [from, to] in minutes, or nil when not set.
  def online_prep_minutes
    [online_prep_min_minutes, online_prep_max_minutes] if online_prep_min_minutes && online_prep_max_minutes
  end

  private

  def online_prep_time_is_a_range
    from = online_prep_min_minutes
    to = online_prep_max_minutes
    if from.nil? != to.nil?
      errors.add(:base, I18n.t("admin.prep_time.errors.both_or_neither"))
    elsif from && to < from
      errors.add(:base, I18n.t("admin.prep_time.errors.wrong_order"))
    end
  end
end
