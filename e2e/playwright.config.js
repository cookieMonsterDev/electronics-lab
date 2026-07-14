// @ts-check
const { defineConfig, devices } = require("@playwright/test");

/**
 * Opt-in browser smoke against a running Equuleus server + local Ollama.
 * Not part of `mix precommit` / CI.
 */
module.exports = defineConfig({
  testDir: "./tests",
  fullyParallel: false,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  workers: 1,
  timeout: 180_000,
  expect: { timeout: 60_000 },
  reporter: "list",
  use: {
    baseURL: process.env.EQUULEUS_BASE_URL || "http://localhost:4000",
    trace: "on-first-retry",
    ...devices["Desktop Chrome"],
  },
});
