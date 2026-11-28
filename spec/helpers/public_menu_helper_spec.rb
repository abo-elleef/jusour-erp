# frozen_string_literal: true

require "rails_helper"

RSpec.describe PublicMenuHelper, type: :helper do
  describe "#public_menu_category_icon_name" do
    def icon_for(name)
      helper.public_menu_category_icon_name(Category.new(name: name))
    end

    it "reads kids and quick meals before the generic meal word" do
      expect(icon_for("وجبات الأطفال")).to eq(:kids)
      expect(icon_for("وجبات على السريع")).to eq(:fries)
      expect(icon_for("وجبات عائلية")).to eq(:family)
      expect(icon_for("وجبات فردية")).to eq(:meal)
    end

    it "matches English names and falls back to a plain dish" do
      expect(icon_for("Beef Burgers")).to eq(:beef)
      expect(icon_for("Chicken sandwiches")).to eq(:chicken)
      expect(icon_for("Chef specials")).to eq(:dish)
    end
  end
end
