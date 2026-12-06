# frozen_string_literal: true

module StorefrontOrders
  # Sales turns a storefront order down. The visitor sees the reason on their
  # tracking page; the note is staff-only. Nothing else exists yet to undo —
  # no customer, invoice or stock was touched when it came in.
  class RejectService
    Result = Struct.new(:error, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...) = new(...).call

    def initialize(request:, user:, reason:, note: nil)
      @request = request
      @user = user
      @reason = reason.to_s
      @note = note.to_s.strip.first(500).presence
    end

    def call
      return Result.new(error: :bad_reason) unless StorefrontOrderRequest::REJECT_REASONS.include?(@reason)

      @request.with_lock do
        return Result.new(error: :not_pending) unless @request.pending_review?

        @request.update!(status: "rejected", reject_reason: @reason, reject_note: @note,
                         decided_by: @user, decided_at: Time.current)
      end
      Result.new
    end
  end
end
