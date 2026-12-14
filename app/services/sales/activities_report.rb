# frozen_string_literal: true

module Sales
  # The Sales → Activities page: every rep-logged contact (call / whatsapp /
  # email / meeting / note) across customers — or across leads — in a date
  # range, plus a per-rep summary. Built because a Bazzar manager asked "which
  # follow-ups happened today, by which rep?" (2026-12-10); until then contacts
  # only showed one customer at a time, on its Activity tab.
  #
  # System entries (tickets, stage/assignment changes, merges) are left out:
  # they are not contacts.
  #
  # Visibility follows Sales::OwnershipScope: a rep without sales:see_all sees
  # the contacts on their own customers / leads (whoever logged them); leads
  # are also narrowed to the user's locations, as on the leads list.
  #
  # Dates are calendar days in the app time zone (contacts are made in working
  # hours; no business-day shift applies).
  class ActivitiesReport
    KINDS = %w[customers leads].freeze
    SORTS = %w[occurred_at rep subject next_follow_up_on].freeze
    DEFAULT_SORT = "occurred_at"
    TYPES = TimelineActivity::LOGGABLE_TYPES

    # One row of the per-rep summary. Follow-ups still waiting (the rep's
    # customers / open leads whose next follow-up is today or earlier), split
    # by the date range: due_in_range — dated inside it; due_before — dated
    # before it starts. A rep with nothing logged but work waiting still shows
    # up. Waiting follow-ups dated after the range are in neither.
    RepRow = Struct.new(:user_id, :name, :total, :by_type, :subjects, :due_in_range, :due_before,
                        keyword_init: true)

    attr_reader :kind, :from, :to, :rep_id, :activity_type, :search, :sort, :direction

    def initialize(user:, kind:, from:, to:, rep_id: nil, activity_type: nil, search: nil, sort: nil, direction: nil)
      @user = user
      @ownership = OwnershipScope.for(user)
      @kind = KINDS.include?(kind) ? kind : KINDS.first
      @from = from
      @to = to
      @rep_id = rep_id.presence
      @activity_type = activity_type.presence_in(TYPES)
      @search = search.to_s.strip.presence
      @sort = SORTS.include?(sort) ? sort : DEFAULT_SORT
      @direction = %w[asc desc].include?(direction) ? direction : (@sort == DEFAULT_SORT ? "desc" : "asc")
    end

    def leads? = kind == "leads"

    # The page's list, sorted, with the subject, rep and comment count loaded.
    def rows
      filtered
        .joins(subject_association)
        .left_joins(:user)
        .includes(:user, subject_association)
        .select("#{table}.*", "(#{comments_count_sql}) AS comments_count")
        .order(Arel.sql(order_sql))
    end

    def count
      filtered.count
    end

    # Distinct customers / leads reached — not the sum of the per-rep column,
    # which counts a customer twice when two reps contacted them.
    def reached_count
      filtered.distinct.count(subject_key)
    end

    # Per-rep summary for the same filters, biggest first; reps with follow-ups
    # due but no contacts in the range are added at the bottom.
    def by_rep
      totals = filtered.group(:user_id).count
      types = filtered.group(:user_id, :activity_type).count
      subjects = filtered.group(:user_id).distinct.count(subject_key)
      in_range = due_by_rep(from..[to, Date.current].min)
      before = due_by_rep(nil...from)
      # A search or type filter asks about matching contacts; reps with only
      # follow-ups waiting join the list when the page is about the whole day.
      ids = search || activity_type ? totals.keys : (totals.keys + in_range.keys + before.keys).uniq
      names = User.unscoped.where(id: ids.compact).pluck(:id, :name).to_h

      ids.map do |id|
        RepRow.new(
          user_id: id, name: names[id],
          total: totals[id].to_i,
          by_type: TYPES.index_with { |type| types[[id, type]].to_i },
          subjects: subjects[id].to_i,
          due_in_range: in_range[id].to_i,
          due_before: before[id].to_i
        )
      end.sort_by { |row| [-row.total, -(row.due_in_range + row.due_before), row.name.to_s] }
    end

    private

    attr_reader :user, :ownership

    def model = leads? ? LeadActivity : CustomerActivity
    def table = model.table_name
    def subject_association = leads? ? :lead : :customer
    def subject_table = leads? ? "leads" : "customers"
    def subject_key = leads? ? :lead_id : :customer_id

    # Every filter except sorting; the summary and the list share it.
    def filtered
      scope = model.where(activity_type: activity_type || TYPES)
      scope = scope.where(occurred_at: from.beginning_of_day..to.end_of_day)
      scope = scope.where(subject_key => visible_subjects.select(:id))
      scope = scope.where(user_id: rep_id) if rep_id
      scope = apply_search(scope) if search
      scope
    end

    def visible_subjects
      return ownership.customers unless leads?

      leads = ownership.leads
      leads = leads.where(location_id: user.accessible_location_ids) unless user.all_locations?
      leads
    end

    # The customer's / lead's name, email or either phone (a phone matches with
    # or without spaces and dashes), or the contact's own note.
    def apply_search(scope)
      like = "%#{ActiveRecord::Base.sanitize_sql_like(search)}%"
      digits = search.gsub(/\D/, "")
      conditions = %w[name email].map { |col| "#{subject_table}.#{col} ILIKE :like" }
      conditions << "#{table}.note ILIKE :like"
      if digits.length >= 3
        %w[phone phone_secondary].each do |col|
          conditions << "regexp_replace(COALESCE(#{subject_table}.#{col}, ''), '\\D', '', 'g') LIKE :digits"
        end
      end
      scope.joins(subject_association).where(conditions.join(" OR "), like: like, digits: "%#{digits}%")
    end

    # Waiting follow-ups (due_for_follow_up: today or earlier) dated in dates.
    def due_by_rep(dates)
      return {} if dates.begin && dates.end && dates.begin > dates.end

      due = visible_subjects.due_for_follow_up.where(next_follow_up_at: dates)
      due = due.where(assigned_user_id: rep_id) if rep_id
      due.group(:assigned_user_id).count
    end

    def comments_count_sql
      ActivityComment.where(commentable_type: model.name)
        .where("activity_comments.commentable_id = #{table}.id").select("COUNT(*)").to_sql
    end

    def order_sql
      column = {
        "occurred_at" => "#{table}.occurred_at",
        "rep" => "users.name",
        "subject" => "#{subject_table}.name",
        "next_follow_up_on" => "#{table}.next_follow_up_on"
      }.fetch(sort)
      "#{column} #{direction} NULLS LAST, #{table}.occurred_at DESC, #{table}.id"
    end
  end
end
