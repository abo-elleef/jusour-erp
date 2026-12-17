# frozen_string_literal: true

module MenuItemImageVariants
  extend ActiveSupport::Concern

  VARIANTS = {
    pos: 320,
    public_menu: 256,
    # Hero photo and photo-grid cards on the online menu (public/menus#show).
    public_menu_large: 640
  }.freeze

  # The wide picture chat and social apps show for a shared menu link (og:image).
  SHARE_SIZE = [1200, 630].freeze

  included do
    has_one_attached :image do |attachable|
      VARIANTS.each do |name, size|
        attachable.variant name, **transformations_for(size), preprocessed: true
      end
      attachable.variant :share, **transformations_for(*SHARE_SIZE), preprocessed: true
    end
  end

  class_methods do
    def transformations_for(width, height = width)
      base = { resize_to_fill: [width, height], format: :jpeg }

      if Rails.application.config.active_storage.variant_processor == :mini_magick
        base.merge(quality: 82)
      else
        base.merge(saver: { quality: 82 })
      end
    end
  end

  def image_for(variant)
    return unless image.attached?

    image.variant(variant)
  end
end
