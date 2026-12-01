// Where the dashboard finds Supabase and the Link Check API. Every value here is public: the
// publishable key only reaches what row-level security allows the signed-in admin to see.
// vendor/supabase.js is supabase-js 2.119.0 (dist/umd/supabase.js from the npm package).
window.LINKCHECK = {
  supabaseUrl: "https://wjwyepdrqdxqnvqscona.supabase.co",
  supabaseKey: "sb_publishable_x2muDn7cF26MklIKx4KgIQ_eOE6jC3L",
  apiUrl: "https://link-check-api.vercel.app",
  extensionId: "onoabakopomlemippcioahjfjfaaefgh",
  updateUrl: "https://falconxyx.github.io/link-check/extension/update.xml",
  crxUrl: "https://falconxyx.github.io/link-check/extension/linkcheck.crx",
};
