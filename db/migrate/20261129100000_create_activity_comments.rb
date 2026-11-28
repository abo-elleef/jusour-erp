# frozen_string_literal: true

# A comment thread under one lead or customer timeline entry, so a manager can
# coach the rep who logged it and the rep can reply (Bazzar request,
# 2026-11-29). Not tenant-scoped directly: always reached through its activity,
# whose lead or customer is.
class CreateActivityComments < ActiveRecord::Migration[7.1]
  def change
    create_table :activity_comments, id: :uuid do |t|
      t.string :commentable_type, null: false
      t.uuid :commentable_id, null: false
      t.references :user, type: :uuid, null: false, foreign_key: true
      t.text :body, null: false
      t.datetime :edited_at
      t.timestamps
    end
    add_index :activity_comments, %i[commentable_type commentable_id created_at],
      name: "index_activity_comments_on_commentable_and_created_at"
  end
end
