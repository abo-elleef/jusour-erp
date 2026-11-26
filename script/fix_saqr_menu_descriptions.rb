# frozen_string_literal: true

# One-off: bring SAQR's menu item names and descriptions in line with the printed
# menu (the 9 menu pages shared on 2026-11-26), branch المطعم.
#
# Only names and descriptions change. Prices, modifiers, recipes and branch
# availability are not touched. Menu items are company-wide, so a change shows
# on every SAQR branch that sells the item (the output lists those branches).
#
# Run on production:
#   heroku run rails console -a rest-management-system
#   load "script/fix_saqr_menu_descriptions.rb"
#
# It is a dry run by default (prints old → new, then rolls back). To save:
#   $apply = true
#   load "script/fix_saqr_menu_descriptions.rb"
#
# Safe to re-run: an item already matching its target is reported "unchanged".
# An item whose name is not found (or matches more than one row) stops the run
# before anything is saved.

DRY_RUN = ($apply != true)
COMPANY_SLUG = "saqr"

# current name => { name: new name (optional), description: new description (optional) }
CHANGES = {
  # ---- Chicken sandwiches
  "أوريجينال"   => { description: "صدور دجاج فريش، صوص شيدر، مايونيز، مخلل، كابوتشا" },
  "سبايس كرافت" => { description: "صدور دجاج فريش، صوص شيدر، مايونيز سبايسي، كابوتشا، هالابينو" },
  "رانشي مانشي" => { description: "صدور دجاج فريش، صوص رانش، حلقات بصل، تركي مدخن، مايونيز، مخلل، كابوتشا" },
  "تشيز لافرز"  => { description: "صدور دجاج فريش، صوص شيدر، موتزريلا ستيكس، مايونيز، مخلل، كابوتشا" },
  "تشيكن رن"    => { name: "تشيكن ران",
                     description: "صدور دجاج فريش، صوص كريمي، موتزريلا ستيكس، تركي مدخن، حلقات بصل، مخلل، كابوتشا، مايونيز" },
  "تشيكن راب"   => { description: "خبز تورتيلا، صدور دجاج فريش، صوص شيدر، تركي مدخن، مايونيز أو مايونيز سبايسي" },
  "بيج فيلر"    => { description: "خبز الفيلر، صدور دجاج فريش، صوص شيدر، تركي مدخن، كابوتشا، مايونيز أو مايونيز سبايسي وهالابينو" },

  # ---- Beef sandwiches
  "أولد سكول"           => { description: "لحم بيف خالص، صوص بيج تاستي، مايونيز، طماطم، مخلل، كابوتشا" },
  "فولكانو"             => { description: "لحم بيف خالص، صوص شيدر، هالابينو، مايونيز سبايسي، كابوتشا" },
  "كارمالايزد باربيكيو" => { description: "لحم بيف خالص، بصل مكرمل، مايونيز، صوص باربيكيو، كابوتشا" },
  "مشروم مارفلز"        => { description: "لحم بيف خالص، صوص مشروم، صوص شيدر، مايونيز، مخلل، كابوتشا" },
  "ديسكفري"             => { description: "لحم بيف خالص، حلقات بصل، طماطم، موتزريلا ستيكس، مايونيز، بيف مدخن، صوص بيج تاستي، مخلل، كابوتشا" },

  # ---- Quick meals
  "تشيز فرايز"     => { description: "فرايز متبلة + صوص جبنة شيدر" },
  "فاير فرايز"     => { description: "فرايز متبلة + صوص جبنة شيدر + شرائح هالابينو + صوص سويت شيلي" },
  "كرانشي فرايز"   => { description: "فرايز متبلة + صوص جبنة شيدر + قطع استربس" },
  "وجبة ريزو جريل" => { description: "2 قطعة استربس مشوي + أرز + صوص" },

  # ---- Individual meals
  "وجبة صولو 3 قطع"    => { description: "3 قطع استربس + بطاطس + 2 خبز + صوص + كاتشب" },
  "توين تندر 5 قطع"    => { description: "5 قطع استربس + بطاطس + 3 خبز + كولسلو + صوص + كاتشب" },
  "تندر اكسترا 7 قطع" => { description: "7 قطع استربس + بطاطس + 3 خبز + كولسلو + صوص + كاتشب" },

  # ---- Family meals
  "فاميلي ميل 9 قطع"         => { description: "9 قطع دجاج + بطاطس كبير + 4 خبز + كولسلو كبير + صوص + كاتشب" },
  "فاميلي استربس 12 قطعة"    => { description: "12 قطعة استربس + بطاطس كبير + 5 خبز + 1 كولسلو + 2 صوص + لتر كولا" },
  "وجبة العيلة 12 قطعة"      => { description: "12 قطعة دجاج + بطاطس كبير + 6 خبز + كولسلو كبير + 2 صوص + كاتشب + لتر كولا" },
  "فرايتي ميل 12 قطعة"       => { description: "6 قطع دجاج + 6 قطع استربس + بطاطس كبير + 6 خبز + كولسلو كبير + 2 صوص + كاتشب + لتر كولا" },
  "وجبة اقتصادية 15 قطعة"    => { description: "15 قطعة دجاج + بطاطس عائلي + 7 خبز + كولسلو كبير + 2 صوص + كاتشب + لتر كولا" },
  "سوبر فاميلي ميل 18 قطعة" => { description: "18 قطعة دجاج + بطاطس عائلي + 9 خبز + 2 كولسلو كبير + 3 صوص + كاتشب + لتر كولا" },

  # ---- Name typos
  "ثاورند ايلاند" => { name: "ثاوزند ايلاند" },
  "فرايز "        => { name: "فرايز" } # trailing space
}.freeze

company = Company.find_by!(slug: COMPANY_SLUG)
Current.company = company
items = MenuItem.unscoped_by_company.where(company_id: company.id)

# Resolve every row first, so a missing or ambiguous name stops the run before any write.
resolved = CHANGES.map do |current_name, attrs|
  matches = items.where(name: current_name).to_a
  raise "No menu item named #{current_name.inspect}" if matches.empty?
  raise "#{matches.size} menu items named #{current_name.inspect}: #{matches.map(&:id).inspect}" if matches.size > 1

  if (new_name = attrs[:name]) && items.where(name: new_name).where.not(id: matches.first.id).exists?
    raise "Renaming #{current_name.inspect} would clash with an existing item named #{new_name.inspect}"
  end
  [matches.first, attrs]
end

puts "Company: #{company.name} | Items: #{resolved.size} | DRY_RUN=#{DRY_RUN}"
counts = Hash.new(0)

ActiveRecord::Base.transaction do
  resolved.each do |item, attrs|
    branches = item.location_menu_items.select(&:available?).map { |lmi| lmi.location.name }.sort
    old_name = item.name
    old_desc = item.description
    item.assign_attributes(attrs)

    unless item.changed?
      counts[:unchanged] += 1
      puts "unchanged  #{old_name}"
      next
    end

    item.save!
    counts[:updated] += 1
    puts "\nupdated    #{old_name}#{"  →  #{item.name}" if item.name != old_name}   [#{branches.join(', ')}]"
    if item.description != old_desc
      puts "  old: #{old_desc.inspect}"
      puts "  new: #{item.description.inspect}"
    end
  end

  puts "\n#{counts.inspect}"

  if DRY_RUN
    puts "DRY RUN — rolling back. Set $apply = true and run again to save."
    raise ActiveRecord::Rollback
  end
end
