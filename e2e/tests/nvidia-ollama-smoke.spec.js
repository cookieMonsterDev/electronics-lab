// @ts-check
const { test, expect } = require("@playwright/test");

/**
 * Smoke: NVIDIA (NVDA) company + Ollama chat (qwen3:8b).
 *
 * Preconditions (see README):
 * - `mix phx.server` with EQUULEUS_UI_MODE=web
 * - Ollama running with `qwen3:8b` pulled
 * - `bash e2e/seed_nvidia.sh` (or NVIDIA already in Companies)
 * - OLLAMA_CHAT_MODEL=qwen3:8b
 */
test.describe("NVIDIA + Ollama chat smoke", () => {
  test("shows thinking then an assistant reply for NVDA", async ({ page }) => {
    await page.goto("/settings");
    await expect(page.locator("#sidebar-settings")).toBeVisible();
    await page.locator("#active-chat-backend-ollama").check();
    await expect(page.locator("#active-chat-backend-ollama")).toBeChecked();

    await page.goto("/companies");
    await expect(page.getByRole("link", { name: /NVDA|NVIDIA/i }).first()).toBeVisible({
      timeout: 15_000,
    });

    await page.goto("/");
    await expect(page.locator("#new-conversation")).toBeVisible();
    await page.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());

    const composer = page.locator("form[phx-submit='send_message'] textarea[name='text']");
    await composer.fill(
      "What is NVIDIA's (NVDA) ticker and company name from tracked companies?"
    );
    await expect(composer).toHaveValue(/NVIDIA/);
    await page.locator("form[phx-submit='send_message'] button[type='submit']").click();

    // Thinking may be brief if the model answers quickly — accept either phase.
    await expect(
      page.locator("[data-role='thinking'], [data-role='assistant']").first()
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.locator("#backend-picker")).toHaveValue("ollama", { timeout: 15_000 });

    await expect(page.locator("[data-role='assistant']").first()).toBeVisible({
      timeout: 120_000,
    });
    await expect(page.locator("[data-role='error']")).toHaveCount(0);
    await expect(page.locator("#conversations a[aria-current='page']")).toBeVisible();
    await expect(
      page.locator("form[phx-submit='send_message'] textarea[name='text']:not([disabled])")
    ).toBeVisible({ timeout: 120_000 });
  });
});
