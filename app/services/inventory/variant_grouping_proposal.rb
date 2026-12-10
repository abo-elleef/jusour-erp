# frozen_string_literal: true

module Inventory
  # Suggests product families from products that are not in one yet, for the
  # owner to check on the grouping page. Nothing is written here.
  #
  # Two signals, tried in this order:
  # 1. Dotted codes: "21.1", "21.2" … share the parent code "21". The family
  #    name is the start the names have in common; each value is the rest.
  # 2. Names that differ only in their last word: "Parion A1", "Parion A2" →
  #    family "Parion", values "A1", "A2".
  # A group needs at least two products. When a saved value list holds every
  # value of a group, its name is offered as the option name.
  #
  # Active products lead each group: they are listed first and win a repeated
  # value, so an old inactive copy is the one marked as the duplicate. A group
  # counts as active when at least two of its products are active.
  class VariantGroupingProposal
    Member = Struct.new(:ingredient, :value, :duplicate, keyword_init: true)
    Proposal = Struct.new(:key, :family_name, :option_name, :members, :source, :existing_family, keyword_init: true) do
      def values = members.map(&:value)
      def active_members = members.select { |m| m.ingredient.active? }
      def active? = active_members.size >= 2
    end

    def self.call(...) = new(...).call

    def initialize(ingredients:, presets: OptionPreset.all, families: ProductFamily.all)
      @ingredients = ingredients.to_a
      @presets = presets.to_a
      @families = families.to_a.index_by { |f| f.name.downcase }
    end

    def call
      used = Set.new
      proposals = by_code(used) + by_last_word(used)
      proposals.sort_by { |p| p.family_name.downcase }
    end

    private

    def by_code(used)
      groups = @ingredients.group_by { |i| i.code.to_s[/\A(.+)\.\d+\z/, 1] }.except(nil)
      groups.filter_map do |parent_code, members|
        next if members.size < 2

        names = members.map { |m| m.name.to_s.squish }
        prefix = common_word_prefix(names)
        next if prefix.blank?

        rows = members.sort_by { |m| m.code.to_s.split(".").last.to_i }.map do |m|
          Member.new(ingredient: m, value: tidy_value(m.name.to_s.squish.delete_prefix(prefix)))
        end
        next if rows.any? { |r| r.value.blank? }

        used.merge(members.map(&:id))
        build("code:#{parent_code}", prefix, rows, :code)
      end
    end

    def by_last_word(used)
      candidates = @ingredients.reject { |i| used.include?(i.id) }
      groups = candidates.group_by do |i|
        words = i.name.to_s.squish.split
        words.size < 2 ? nil : words[0..-2].join(" ").downcase
      end.except(nil)
      groups.filter_map do |key, members|
        next if members.size < 2

        family_name = most_common(members.map { |m| m.name.to_s.squish.split[0..-2].join(" ") })
        rows = members.sort_by { |m| m.name.downcase }
          .map { |m| Member.new(ingredient: m, value: tidy_value(m.name.to_s.squish.split.last)) }
        build("name:#{key}", family_name, rows, :name)
      end
    end

    def build(key, family_name, rows, source)
      rows = rows.each_with_index.sort_by { |row, i| [row.ingredient.active? ? 0 : 1, i] }.map(&:first)
      seen = Set.new
      rows.each do |row|
        row.duplicate = !seen.add?(row.value.downcase)
      end
      values = rows.map { |r| r.value.downcase }
      preset = @presets.find { |p| values.all? { |v| p.values.map(&:downcase).include?(v) } }
      Proposal.new(key: key, family_name: family_name, option_name: preset&.name.to_s, members: rows,
        source: source, existing_family: @families[family_name.downcase])
    end

    # The whole words every name starts with: "Teka Burs - Made in Italy".
    def common_word_prefix(names)
      split = names.map(&:split)
      shortest = split.min_by(&:size)
      count = shortest.each_index.take_while { |i| split.all? { |w| w[i] == shortest[i] } }.size
      count = [count, shortest.size - 1].min
      split.first.first(count).join(" ").sub(/[\s\-–—:|,]+\z/, "")
    end

    # "- barrel bur blue" → "barrel bur blue"; "(kit)" → "kit".
    def tidy_value(text)
      text.to_s.squish.sub(/\A[\s\-–—:|,]+/, "").sub(/\A\((.*)\)\z/, '\1').squish
    end

    # The spelling most products use; on a tie, the one with more capitals ("Parion Flow" over "parion Flow").
    def most_common(list)
      list.tally.max_by { |name, n| [n, name.count("A-Z"), name] }.first
    end
  end
end
