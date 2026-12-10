# frozen_string_literal: true

module Sales
  # Keeps a draft credit note's bundle lines in step with its bundles. Run from
  # CreditNote before validation, so the lines always follow the invoice bundle
  # and never what a form sent for them.
  #
  # Each returned bundle becomes one credit line per product on the invoice
  # bundle: quantity = the product's quantity per bundle × bundles returned,
  # amount = what the customer paid for the bundle (line totals less their
  # share of the invoice discount) pro rata, shared over the products. The
  # amount is cut cumulatively — what all returns of this bundle so far should
  # credit, minus what earlier ones did — so returning a bundle in pieces still
  # adds up to exactly what was paid.
  class CreditNoteBundleLines
    POSITION_BASE = 10_000

    def self.sync(credit_note) = new(credit_note).sync

    def initialize(credit_note)
      @credit_note = credit_note
    end

    def sync
      @credit_note.credit_note_bundles.each_with_index do |note_bundle, index|
        lines = lines_for(note_bundle)
        if note_bundle.marked_for_destruction?
          lines.each(&:mark_for_destruction)
        else
          rebuild(note_bundle, lines, index)
        end
      end
    end

    private

    def lines_for(note_bundle)
      @credit_note.credit_note_lines.select do |line|
        line.association(:credit_note_bundle).target.equal?(note_bundle) ||
          (note_bundle.persisted? && line.credit_note_bundle_id == note_bundle.id)
      end
    end

    def rebuild(note_bundle, lines, bundle_index)
      invoice_bundle = note_bundle.customer_invoice_bundle
      count = note_bundle.quantity.to_i
      sold = invoice_bundle&.quantity.to_i
      return if count <= 0 || sold <= 0 # quantity / invoice validations report it

      note_bundle.prepare_variant_picks
      before = invoice_bundle.returned_quantity(except: @credit_note)
      sources = invoice_bundle.customer_invoice_lines.to_a
      paid = sources.map { |source| source.line_total_cents.to_i - source.discount_share_cents.to_i }
      # Cut the bundle's total first, then share it over what comes back by
      # what each was paid — rounding each product on its own could add a cent.
      amount = cut(paid.sum, sold, before + count) - cut(paid.sum, sold, before)
      returns = returned_parts(note_bundle, sources, paid, sold, count)
      shares = BundleLines.split(amount, returns.map(&:weight))
      # A line set aside by an earlier pass is never brought back: build afresh.
      pool = lines.reject(&:marked_for_destruction?)

      returns.each_with_index do |part, i|
        line = pool.find { |l| l.ingredient_id == part.source.ingredient_id } ||
               @credit_note.credit_note_lines.build(credit_note_bundle: note_bundle, ingredient_id: part.source.ingredient_id)
        pool.delete(line)

        total = shares[i]
        line.assign_attributes(
          unit: part.source.unit,
          quantity: part.quantity,
          line_total_cents: total,
          unit_price_cents: part.quantity.zero? ? 0 : (total.to_d / part.quantity).round,
          position: POSITION_BASE + (bundle_index * 100) + i
        )
      end

      pool.each(&:mark_for_destruction)
    end

    Part = Struct.new(:source, :quantity, :weight, keyword_init: true)

    # What comes back: each fixed product pro rata (its quantity per bundle ×
    # bundles returned), and of an "any version" item the versions the rep
    # picked. Weights put every part on the scale of the whole sale, so the
    # credit shares follow what each was paid.
    def returned_parts(note_bundle, sources, paid, sold, count)
      fixed = sources.each_with_index.filter_map do |source, i|
        next if source.bundle_family_id.present?

        Part.new(source: source, quantity: source.quantity.to_d / sold * count, weight: paid[i])
      end
      picked = note_bundle.variant_picks.flat_map do |family_id, entry|
        (entry["picks"] || {}).filter_map do |ingredient_id, units|
          i = sources.index { |s| s.bundle_family_id.to_s == family_id && s.ingredient_id.to_s == ingredient_id }
          next if i.nil? || sources[i].quantity.to_d.zero?

          per_unit = paid[i].to_r / sources[i].quantity.to_d.to_r
          Part.new(source: sources[i], quantity: units.to_d, weight: per_unit * units.to_i * sold / count)
        end
      end
      fixed + picked
    end

    # What returning `returned` of `sold` bundles credits in all.
    def cut(paid, sold, returned)
      (paid.to_r * [returned, sold].min / sold).round
    end
  end
end
