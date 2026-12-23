import { defineConfig } from "cf/config"

export default defineConfig({
  worker: {
    name: "corral",
    compatibilityDate: "2026-12-01",
    domains: ["corral.noahpham.me"],
    assets: { notFoundHandling: "404-page" },
  },
})
