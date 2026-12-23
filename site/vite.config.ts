import { readFileSync } from "node:fs"
import { cloudflare } from "@cloudflare/vite-plugin"
import { defineConfig } from "vite"

const version = readFileSync(new URL("../VERSION", import.meta.url), "utf8").trim()

export default defineConfig({
  plugins: [cloudflare(), { name: "version", transformIndexHtml: (html) => html.replaceAll("%VERSION%", version) }],
})
