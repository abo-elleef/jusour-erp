# frozen_string_literal: true

require "diff/lcs"

module Sales
  # Every correction of one activity, newest first, and the text it started
  # with. The audits hold each change as [old, new], so the original is the old
  # side of a field's first change, or today's value if it never changed.
  class ActivityHistory
    Version = Struct.new(:at, :user, :changes, keyword_init: true)
    Change = Struct.new(:field, :from, :to, keyword_init: true)

    # Below this share of kept words a note was rewritten, not corrected, and
    # marking single words would only be confetti: show old and new whole.
    MIN_KEPT = 0.4

    attr_reader :activity

    def initialize(activity)
      @activity = activity
    end

    def versions
      @versions ||= audits.reverse.map do |audit|
        Version.new(at: audit.created_at, user: audit.user, changes: changes_in(audit))
      end
    end

    def original(field)
      first = audits.find { |audit| audit.audited_changes.key?(field.to_s) }
      first ? first.audited_changes[field.to_s].first : activity[field]
    end

    # The fields besides the note that were ever corrected.
    def changed_fields
      TimelineActivity::AUDITED_FIELDS.select { |f| f != "note" && audits.any? { |a| a.audited_changes.key?(f) } }
    end

    # [[:same | :removed | :added, text], ...] in reading order.
    def self.diff(from, to)
      old_words = from.to_s.scan(/\S+\s*/)
      new_words = to.to_s.scan(/\S+\s*/)
      steps = Diff::LCS.sdiff(old_words.map(&:strip), new_words.map(&:strip))
      kept = steps.count(&:unchanged?)
      if kept < MIN_KEPT * [old_words.size, new_words.size].max
        return [[:removed, from.to_s], [:added, to.to_s]].reject { |_, text| text.blank? }
      end

      steps.chunk_while { |a, b| a.unchanged? == b.unchanged? }.flat_map do |run|
        if run.first.unchanged?
          [[:same, run.map { |s| new_words[s.new_position] }.join]]
        else
          removed = run.select(&:old_element).map { |s| old_words[s.old_position] }.join
          added = run.select(&:new_element).map { |s| new_words[s.new_position] }.join
          [[:removed, removed], [:added, added]].reject { |_, text| text.blank? }
        end
      end
    end

    private

    def audits
      @audits ||= activity.audits.where(action: "update").includes(:user).reorder(:version).to_a
    end

    def changes_in(audit)
      TimelineActivity::AUDITED_FIELDS.filter_map do |field|
        from, to = audit.audited_changes[field]
        Change.new(field: field, from: from, to: to) if audit.audited_changes.key?(field)
      end
    end
  end
end
