# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_01_100002) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "checks", force: :cascade do |t|
    t.uuid "organization_id", null: false
    t.bigint "device_id"
    t.string "trigger", default: "navigation", null: false
    t.text "url", null: false
    t.string "host", null: false
    t.string "domain"
    t.text "final_url"
    t.string "verdict", null: false
    t.float "score", default: 0.0, null: false
    t.jsonb "reasons", default: [], null: false
    t.jsonb "signals", default: {}, null: false
    t.jsonb "answers"
    t.jsonb "redirects"
    t.string "page_title"
    t.text "text_excerpt"
    t.string "download_filename"
    t.string "sandbox_error"
    t.string "decisions_error"
    t.integer "duration_ms"
    t.string "screenshot_path"
    t.datetime "overridden_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["device_id"], name: "index_checks_on_device_id"
    t.index ["organization_id", "created_at"], name: "index_checks_on_organization_id_and_created_at"
  end

  create_table "devices", force: :cascade do |t|
    t.uuid "organization_id", null: false
    t.string "uid", null: false
    t.string "label"
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["organization_id", "uid"], name: "index_devices_on_organization_id_and_uid", unique: true
  end

  create_table "domain_records", force: :cascade do |t|
    t.string "domain", null: false
    t.date "registered_on"
    t.datetime "checked_at", null: false
    t.index ["domain"], name: "index_domain_records_on_domain", unique: true
  end

  create_table "feed_entries", force: :cascade do |t|
    t.string "host", null: false
    t.string "source", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["host"], name: "index_feed_entries_on_host", unique: true
  end

  create_table "organizations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "owner_id", null: false
    t.string "name", limit: 80, null: false
    t.string "api_key", null: false
    t.text "gemini_api_key"
    t.text "allowlist"
    t.text "protected_domains"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["api_key"], name: "index_organizations_on_api_key", unique: true
    t.index ["owner_id"], name: "index_organizations_on_owner_id", unique: true
  end

  add_foreign_key "checks", "devices", on_delete: :nullify
  add_foreign_key "checks", "organizations"
  add_foreign_key "devices", "organizations"
end
