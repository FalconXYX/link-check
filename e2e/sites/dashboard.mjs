// Serves the dashboard (docs/) on http://127.0.0.1:8765 for the end-to-end tests, with a config.js that
// points it at the local Supabase and api instead of production. e2e/run.sh sets E2E_SUPABASE_URL and
// E2E_SUPABASE_ANON_KEY (public by design): the local Realtime refuses publishable keys on its
// websocket, and the anon key reaches the same role, so the live list gets its events.
import fs from "node:fs/promises";
import http from "node:http";
import path from "node:path";
import vm from "node:vm";

const DOCS = path.resolve(import.meta.dirname, "../../docs");
const PORT = 8765;
const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".svg": "image/svg+xml" };

// docs/config.js with the local addresses in place of the production ones.
async function localConfig() {
  const window = {};
  vm.runInNewContext(await fs.readFile(path.join(DOCS, "config.js"), "utf8"), { window });
  const config = {
    ...window.LINKCHECK,
    supabaseUrl: process.env.E2E_SUPABASE_URL,
    supabaseKey: process.env.E2E_SUPABASE_ANON_KEY,
    apiUrl: "http://localhost:3000",
  };
  return `window.LINKCHECK = ${JSON.stringify(config)};\n`;
}

http
  .createServer(async (req, res) => {
    try {
      const { pathname } = new URL(req.url, "http://localhost");
      const file = path.join(DOCS, path.normalize(decodeURIComponent(pathname)), pathname.endsWith("/") ? "index.html" : "");
      if (!file.startsWith(`${DOCS}${path.sep}`)) throw new Error("outside docs/");
      const body = pathname === "/config.js" ? await localConfig() : await fs.readFile(file);
      res.writeHead(200, { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream" });
      res.end(body);
    } catch {
      res.writeHead(404, { "Content-Type": "text/plain" });
      res.end("not found");
    }
  })
  .listen(PORT, "127.0.0.1", () => console.log(`dashboard on :${PORT}`));
