# frozen_string_literal: true

module Inventory
  # Where each stock batch came from, for the ingredient Batches tab and its
  # CSV. Nothing new is stored: the answer is read from what batch creation
  # already leaves behind, in this order:
  #
  # 1. The movement that created the batch (purchases, production output,
  #    transfer arrivals and their undo point their addition row at the batch).
  # 2. "ADJ-<movement id>" in batch_reference: manual adds and stock-take
  #    overages create the batch before their movement row exists.
  # 3. The vendor invoice line, for purchase batches older than (1), and as
  #    the document of older purchase movements that carry no source.
  # 4. "RESYNC-<date>": the one-off batch clean-up.
  #
  # Anything else shows its bare batch_reference, or nothing.
  class BatchSources
    Source = Struct.new(:kind, :document, :reference, keyword_init: true)

    ADJ_REFERENCE = /\AADJ-(\h{8}-\h{4}-\h{4}-\h{4}-\h{12})(?:-undo)?\z/
    DOCUMENT_INCLUDES = %i[source stock_transfer vendor_credit_note].freeze

    def self.for(batches)
      new(batches).call
    end

    def initialize(batches)
      @batches = batches.to_a
    end

    # { batch_id => Source }; every batch gets one.
    def call
      creators = creating_movements
      referenced = referenced_movements

      @batches.to_h do |batch|
        [batch.id, source_for(batch, creators[batch.id], referenced)]
      end
    end

    private

    def source_for(batch, creator, referenced)
      adjustment_id = batch.batch_reference.to_s[ADJ_REFERENCE, 1]
      movement = creator || (adjustment_id && referenced[adjustment_id])
      invoice = batch.vendor_invoice_line&.vendor_invoice
      return from_movement(movement, invoice) if movement
      return Source.new(kind: "vendor_invoice", document: invoice) if invoice
      return Source.new(kind: "resync", reference: batch.batch_reference) if batch.batch_reference.to_s.start_with?("RESYNC-")

      Source.new(kind: nil, reference: batch.batch_reference.presence)
    end

    # Older purchase movements carry no source; their batch's invoice line
    # still names the invoice.
    def from_movement(movement, invoice)
      document = movement.source || movement.stock_transfer || movement.vendor_credit_note || invoice
      Source.new(kind: movement.adjustment_type, document: document)
    end

    # The first addition row that names each batch.
    def creating_movements
      return {} if @batches.empty?

      StockAdjustment.where(stock_batch_id: @batches.map(&:id)).additions
        .includes(*DOCUMENT_INCLUDES).order(:created_at)
        .each_with_object({}) { |row, found| found[row.stock_batch_id] ||= row }
    end

    def referenced_movements
      ids = @batches.filter_map { |b| b.batch_reference.to_s[ADJ_REFERENCE, 1] }.uniq
      return {} if ids.empty?

      StockAdjustment.where(id: ids).includes(*DOCUMENT_INCLUDES).index_by(&:id)
    end
  end
end
