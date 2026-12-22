# frozen_string_literal: true

require "rails_helper"

# Android draws the badge from its transparency alone: an opaque picture shows
# as a plain white square in the status bar.
RSpec.describe "Push notification badge" do
  it "is a PNG with an alpha channel" do
    path = Rails.public_path.join("service-worker.js").read[/badge: "([^"]+)"/, 1]
    png = Rails.public_path.join(path.delete_prefix("/")).binread

    expect(png[0, 8]).to eq("\x89PNG\r\n\x1A\n".b)
    expect(png.getbyte(25)).to eq(6) # colour type: RGB with alpha
  end
end
