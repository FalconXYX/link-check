# Supabase only. The dashboard reads checks and devices straight from Supabase as the signed-in
# admin, so every table gets row-level security and each admin sees only their own company. The
# Gemini key column stays out of reach. Plain Postgres (the unit tests) has no auth schema and
# skips all of this. db/schema.rb doesn't carry these rules, so Supabase is set up with
# RAILS_ENV=production bin/rails db:migrate (see config/database.yml and compose.dev.yml).
class LockDownForSupabase < ActiveRecord::Migration[8.1]
  def up
    return unless schema_exists?("auth")

    execute <<~SQL
      DO $$
      DECLARE table_name text;
      BEGIN
        FOR table_name IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
          EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', table_name);
        END LOOP;
      END $$;

      REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
      REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon, authenticated;
      ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon, authenticated;
      ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon, authenticated;

      GRANT SELECT (id, owner_id, name, api_key, allowlist, protected_domains, created_at, updated_at)
        ON public.organizations TO authenticated;
      GRANT SELECT ON public.checks, public.devices TO authenticated;

      CREATE POLICY "Admins read their company" ON public.organizations
        FOR SELECT TO authenticated USING (owner_id = (SELECT auth.uid()));
      CREATE POLICY "Admins read their company's checks" ON public.checks
        FOR SELECT TO authenticated
        USING (organization_id IN (SELECT id FROM public.organizations WHERE owner_id = (SELECT auth.uid())));
      CREATE POLICY "Admins read their company's devices" ON public.devices
        FOR SELECT TO authenticated
        USING (organization_id IN (SELECT id FROM public.organizations WHERE owner_id = (SELECT auth.uid())));

      -- The live list on the dashboard.
      DO $$
      BEGIN
        IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                       WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'checks') THEN
          ALTER PUBLICATION supabase_realtime ADD TABLE public.checks;
        END IF;
      END $$;

      -- Screenshots at "<organization id>/<check id>.jpg", shown to that company's admin through signed URLs.
      INSERT INTO storage.buckets (id, name, public) VALUES ('screenshots', 'screenshots', false)
        ON CONFLICT (id) DO NOTHING;
      CREATE POLICY "Admins read their company's screenshots" ON storage.objects
        FOR SELECT TO authenticated
        USING (bucket_id = 'screenshots' AND (storage.foldername(name))[1] IN
               (SELECT id::text FROM public.organizations WHERE owner_id = (SELECT auth.uid())));
    SQL
  end
end
