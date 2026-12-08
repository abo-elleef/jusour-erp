# frozen_string_literal: true

namespace :storefront_orders do
  # Heroku Scheduler, every 10 minutes. Asks Paymob about card orders whose
  # webhook hasn't arrived and expires card orders left unpaid for a day.
  desc "Check unpaid website card orders with Paymob and expire stale ones"
  task sweep_card_payments: :environment do
    counts = StorefrontOrders::SweepCardPayments.call
    puts "storefront card orders: #{counts.to_h.inspect}"
  end
end
