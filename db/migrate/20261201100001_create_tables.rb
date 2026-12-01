class CreateTables < ActiveRecord::Migration[8.1]
  def change
    # owner_id is the Supabase Auth user (auth.users) who created the company. No foreign key:
    # plain Postgres (the unit tests) has no auth schema.
    create_table :organizations, id: :uuid do |t|
      t.uuid :owner_id, null: false, index: { unique: true }
      t.string :name, limit: 80, null: false
      t.string :api_key, null: false, index: { unique: true }
      t.text :gemini_api_key
      t.text :allowlist
      t.text :protected_domains
      t.timestamps
    end

    create_table :devices do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: true, index: false
      t.string :uid, null: false
      t.string :label
      t.datetime :last_seen_at
      t.timestamps
      t.index %i[organization_id uid], unique: true
    end

    create_table :checks do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: true, index: false
      t.references :device, foreign_key: { on_delete: :nullify }
      t.string :trigger, null: false, default: "navigation"
      t.text :url, null: false
      t.string :host, null: false
      t.string :domain
      t.text :final_url
      t.string :verdict, null: false
      t.float :score, null: false, default: 0
      t.jsonb :reasons, null: false, default: []
      t.jsonb :signals, null: false, default: {}
      t.jsonb :answers
      t.jsonb :redirects
      t.string :page_title
      t.text :text_excerpt
      t.string :download_filename
      t.string :sandbox_error
      t.string :decisions_error
      t.integer :duration_ms
      t.string :screenshot_path
      t.datetime :overridden_at
      t.timestamps
      t.index %i[organization_id created_at]
    end

    create_table :feed_entries do |t|
      t.string :host, null: false, index: { unique: true }
      t.string :source, null: false
      t.timestamps
    end

    create_table :domain_records do |t|
      t.string :domain, null: false, index: { unique: true }
      t.date :registered_on
      t.datetime :checked_at, null: false
    end
  end
end
