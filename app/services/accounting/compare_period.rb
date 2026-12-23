# frozen_string_literal: true

module Accounting
  # The dates a period is compared with.
  #
  #   last_month  the same days one month earlier (1–23 December with 1–23
  #               November; a whole month with the whole month before)
  #   previous    the period just before it
  #   last_year   the same days a year earlier
  #   custom      any dates; without both, the default is used
  #
  # Inside one calendar month the default is last_month: rent paid on the 1st
  # must be compared with the 1st, not with the last three weeks.
  class ComparePeriod
    MODES = %w[last_month previous last_year custom].freeze

    attr_reader :mode, :range

    def initialize(start_date:, end_date:, mode: nil, custom_start: nil, custom_end: nil)
      @start_date = start_date
      @end_date = end_date
      @mode = mode.to_s.presence_in(MODES) || default_mode
      @mode = default_mode if @mode == "custom" && (custom_start.nil? || custom_end.nil?)
      @range = @mode == "custom" ? Range.new(*[custom_start, custom_end].minmax) : send(@mode)
    end

    # Whole calendar months compare with the same number of months before
    # (October with September, a quarter with the quarter before); any other
    # range with the same number of days just before it.
    def self.just_before(start_date, end_date)
      if start_date == start_date.beginning_of_month && end_date == end_date.end_of_month
        months = (end_date.year * 12 + end_date.month) - (start_date.year * 12 + start_date.month) + 1
        (start_date << months)..(start_date - 1)
      else
        finish = start_date - 1
        (finish - (end_date - start_date))..finish
      end
    end

    private

    def default_mode
      @start_date.beginning_of_month == @end_date.beginning_of_month ? "last_month" : "previous"
    end

    def previous = self.class.just_before(@start_date, @end_date)
    def last_month = shifted(1)
    def last_year = shifted(12)

    # A range that ends on a month's last day still does after the shift:
    # 1–30 November goes back to 1–31 October.
    def shifted(months)
      finish = @end_date << months
      finish = finish.end_of_month if @end_date == @end_date.end_of_month
      (@start_date << months)..finish
    end
  end
end
