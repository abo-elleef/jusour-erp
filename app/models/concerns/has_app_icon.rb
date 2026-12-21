# frozen_string_literal: true

# The company's own icon and name for the app its staff install on their phones
# (see InstalledApp). Included by CompanySetting.
module HasAppIcon
  extend ActiveSupport::Concern

  APP_ICON_SIZES = [192, 512].freeze
  # No SVG: ImageMagick would interpret it server-side, which is not worth the risk.
  APP_ICON_CONTENT_TYPES = %w[image/png image/jpeg image/webp].freeze
  APP_ICON_MAX_SIZE = 5.megabytes
  APP_NAME_MAX_LENGTH = 30

  included do
    has_one_attached :app_icon do |attachable|
      APP_ICON_SIZES.each do |size|
        attachable.variant :"px#{size}", **app_icon_transformations(size), preprocessed: true
      end
    end

    attr_reader :remove_app_icon

    validates :app_name, length: { maximum: APP_NAME_MAX_LENGTH }
    validate :app_icon_is_acceptable
    after_save :purge_removed_app_icon
  end

  class_methods do
    # A square PNG with no transparency: iPhones paint see-through parts black.
    # A picture that is not square is centred on white, never cropped.
    def app_icon_transformations(size)
      if Rails.application.config.active_storage.variant_processor == :mini_magick
        { background: "white", flatten: true, resize_and_pad: [size, size, { background: "white" }], format: :png }
      else
        # alpha: true matters: flatten takes the last channel for transparency, so a
        # picture without any would lose its blue and turn grey.
        { resize_and_pad: [size, size, { extend: :white, alpha: true }], flatten: { background: 255 }, format: :png }
      end
    end
  end

  def remove_app_icon=(value)
    @remove_app_icon = ActiveModel::Type::Boolean.new.cast(value)
  end

  private

  def app_icon_is_acceptable
    return unless attachment_changes["app_icon"] && app_icon.attached?

    blob = app_icon.blob
    errors.add(:app_icon, :invalid_image_type) unless APP_ICON_CONTENT_TYPES.include?(blob.content_type)
    errors.add(:app_icon, :image_too_large) if blob.byte_size > APP_ICON_MAX_SIZE
  end

  # "Remove" only applies when no replacement was uploaded in the same save.
  def purge_removed_app_icon
    return unless remove_app_icon && app_icon.attached?
    return if attachment_changes["app_icon"]

    app_icon.purge_later
  end
end
