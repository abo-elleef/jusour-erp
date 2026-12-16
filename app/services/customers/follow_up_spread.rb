# frozen_string_literal: true

module Customers
  # Gives existing customers their first follow-up date, once, so each rep's
  # list is worked through over a window of working days instead of all
  # landing on one day.
  #
  # The rules (agreed with the Bazzar owner, 2026-12-09):
  #   - Each customer stays with their assigned rep; unassigned customers, and
  #     customers of an inactive rep, are skipped.
  #   - No daily limit: every rep's list is spread across the same window, so
  #     a rep with more customers simply gets more per day.
  #   - Fridays are off.
  #   - A customer with no phone (main or secondary) gets no date: nobody to call.
  #   - A customer whose last sale is more than two years old gets no date.
  #   - Never sooner than the follow-up cadence (one month by default) after
  #     the customer's last sale: a recent buyer moves to last sale + cadence
  #     even when that falls past the window.
  #   - Customers that already have a date keep it (re-running is safe).
  #   - Most promising first: by how recently they last bought (bands below),
  #     repeat buyers before one-time buyers, then the most recent sale;
  #     customers who never bought come last.
  #
  #   plan = Customers::FollowUpSpread.new(company, window_days: 30)
  #   plan.assignments  # => { customer_id => date }
  #   plan.apply!       # writes them
  class FollowUpSpread
    STALE_AFTER = 2.years
    # Last-sale age bands, most promising first; a customer who never bought
    # sorts after all of them.
    BANDS = [3.months, 6.months, 12.months, STALE_AFTER].freeze

    Row = Struct.new(:customer_id, :rep_id, :last_sale_on, :sales_count, keyword_init: true)

    attr_reader :company, :start_on, :window_days

    def initialize(company, window_days: 30, start_on: Date.current + 1)
      @company = company
      @window_days = window_days.to_i
      @start_on = start_on.to_date
      raise ArgumentError, "window_days must be positive" unless @window_days.positive?
    end

    # The working days follow-ups are spread over: every day of the window
    # except Fridays.
    def days
      @days ||= (start_on...(start_on + window_days)).select { |day| ::Customer.follow_up_working_day?(day) }
    end

    # { customer_id => date } for every customer that gets a date.
    def assignments
      @assignments ||= rows_by_rep.each_with_object({}) do |(_rep_id, rows), result|
        rows.each_with_index do |row, index|
          # Even spread: position i of n lands on working day floor(i * D / n),
          # so the first days get the most promising customers.
          spread_day = days[index * days.size / rows.size]
          result[row.customer_id] = [spread_day, earliest_after_sale(row.last_sale_on)].compact.max
        end
      end
    end

    # { rep_id => { "customers" =>, "first" =>, "last" =>, "per_day_max" => } }
    def summary
      by_rep = rows_by_rep.transform_values { |rows| rows.map { |row| assignments[row.customer_id] } }
      by_rep.transform_values do |dates|
        per_day = dates.tally
        { "customers" => dates.size, "first" => dates.min, "last" => dates.max,
          "per_day_min" => per_day.values.min, "per_day_max" => per_day.values.max }
      end
    end

    # Dated customers whose follow-up is sooner than the cadence after their
    # last sale, moved to last sale + cadence: { customer_id => [old, new] }.
    # For dates set before the gap rule existed (2026-12-09).
    def too_soon_after_sale
      stats = sale_stats
      scope.where.not(next_follow_up_at: nil).pluck(:id, :next_follow_up_at).each_with_object({}) do |(id, current), result|
        earliest = earliest_after_sale(stats.dig(id, 0))
        result[id] = [current, earliest] if earliest && current < earliest
      end
    end

    def push_too_soon_after_sale!
      moves = too_soon_after_sale
      ::Customer.transaction do
        moves.group_by { |_id, (_old, new_date)| new_date }.each do |date, pairs|
          scope.where(id: pairs.map(&:first)).where(next_follow_up_at: ...date).update_all(next_follow_up_at: date)
        end
      end
      moves.size
    end

    # Customers left without a date, and why.
    def skipped
      @skipped ||= Hash.new(0).tap { |counts| candidate_rows(counts) }
    end

    # Writes the dates, one UPDATE per day; only customers still without one.
    def apply!
      ::Customer.transaction do
        assignments.group_by { |_id, date| date }.each do |date, pairs|
          scope.where(id: pairs.map(&:first), next_follow_up_at: nil).update_all(next_follow_up_at: date)
        end
      end
      assignments.size
    end

    private

    # The company's cadence (Settings, "Follow-ups"); 30 days when unset or off.
    def gap_days
      @gap_days ||= begin
        value = ::CompanySetting.find_by(company_id: company.id)&.customer_follow_up_every_days.to_i
        value.positive? ? value : ::CompanySetting.column_defaults["customer_follow_up_every_days"].to_i
      end
    end

    def earliest_after_sale(last_sale_on)
      ::Customer.follow_up_working_day(last_sale_on + gap_days) if last_sale_on
    end

    def scope
      ::Customer.unscoped_by_company.where(company_id: company.id, deleted_at: nil)
    end

    def rows_by_rep
      @rows_by_rep ||= candidate_rows(Hash.new(0)).group_by(&:rep_id).transform_values { |rows| rows.sort_by { |row| priority(row) } }
    end

    def candidate_rows(skip_counts)
      active_reps = ::User.unscoped.where(company_id: company.id, id: scope.select(:assigned_user_id)).select(&:active?).map(&:id).to_set
      stats = sale_stats
      cutoff = Date.current - STALE_AFTER

      scope.pluck(:id, :assigned_user_id, :next_follow_up_at, :phone, :phone_secondary).filter_map do |id, rep_id, current, phone, phone_secondary|
        last_sale_on, sales_count = stats[id]
        reason =
          if current.present? then :already_dated
          elsif rep_id.nil? then :unassigned
          elsif phone.blank? && phone_secondary.blank? then :no_phone
          elsif !active_reps.include?(rep_id) then :inactive_rep
          elsif last_sale_on && last_sale_on < cutoff then :stale
          end
        if reason
          skip_counts[reason] += 1
          next
        end

        Row.new(customer_id: id, rep_id: rep_id, last_sale_on: last_sale_on, sales_count: sales_count.to_i)
      end
    end

    # { customer_id => [last sale date, number of sales] } over every real sale,
    # in this system or imported (confirmed + historical).
    def sale_stats
      ::CustomerInvoice.unscoped_by_company.where(company_id: company.id, status: %w[confirmed historical])
        .group(:customer_id).pluck(:customer_id, Arel.sql("MAX(invoice_date)"), Arel.sql("COUNT(*)"))
        .to_h { |customer_id, last_on, count| [customer_id, [last_on, count]] }
    end

    def priority(row)
      return [BANDS.size, 0, 0, row.customer_id] if row.last_sale_on.nil?

      age = Date.current - row.last_sale_on
      band = BANDS.index { |limit| row.last_sale_on >= Date.current - limit } || BANDS.size - 1
      repeat = row.sales_count >= 2 ? 0 : 1
      [band, repeat, age.to_i, row.customer_id]
    end
  end
end
