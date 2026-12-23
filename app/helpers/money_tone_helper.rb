# frozen_string_literal: true

# One colour rule for signed money, everywhere in admin: positive is green,
# negative is red, zero is grey. It follows the sign the reader sees, so a
# balance that is flipped for display must be flipped before asking.
#
# It is for balances, nets and variances, and the debit and credit columns of a
# statement of account. Plain amounts (prices, totals) stay black, and amber is
# left to links and warnings.
module MoneyToneHelper
  MONEY_TONES = { positive: "text-green-700", negative: "text-red-700", zero: "text-gray-500" }.freeze
  MONEY_FILLS = { positive: "bg-green-50", negative: "bg-red-50", zero: "bg-white" }.freeze
  MONEY_BORDERS = { positive: "border-green-200", negative: "border-red-200", zero: "border-gray-200" }.freeze

  def money_tone(cents) = MONEY_TONES.fetch(money_sign(cents))

  # For a liability, whose positive is a debt and so not good news: red below
  # zero like the rest, black otherwise.
  def liability_tone(cents) = cents.to_i.negative? ? MONEY_TONES[:negative] : "text-gray-900"

  # The two columns of a statement of account. The balance beside them is debit
  # less credit, so debit takes the positive colour and credit the negative one.
  def debit_tone(cents) = money_tone(cents)
  def credit_tone(cents) = money_tone(-cents.to_i)

  # The tint behind a total row that has a border of its own.
  def money_fill(cents) = MONEY_FILLS.fetch(money_sign(cents))

  # The tinted, bordered box around a headline figure.
  def money_panel(cents) = "#{MONEY_BORDERS.fetch(money_sign(cents))} #{money_fill(cents)}"

  # Takes the stored balance (positive = we owe), as supplier_balance does.
  def supplier_balance_tone(cents) = money_tone(-cents.to_i)

  # Takes any treasury's stored balance, as treasury_balance does.
  def treasury_balance_tone(treasury_type, cents)
    money_tone(cents.to_i * Treasury.display_sign(treasury_type))
  end

  private

  def money_sign(cents)
    cents = cents.to_i
    return :zero if cents.zero?

    cents.positive? ? :positive : :negative
  end
end
