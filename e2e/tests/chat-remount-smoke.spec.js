// @ts-check
const { test, expect } = require("@playwright/test");

/**
 * Smoke: generation survives Chat → Companies → Chat remount.
 *
 * Preconditions (see README):
 * - `mix phx.server` with EQUULEUS_UI_MODE=web
 * - Ollama running with `qwen3:8b` pulled
 * - `bash e2e/seed_nvidia.sh` (or NVIDIA already in Companies)
 * - OLLAMA_CHAT_MODEL=qwen3:8b
 */
test.describe("Chat remount mid-generation", () => {
  test("keeps the in-flight reply across Companies nav hop", async ({ page }) => {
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
      "In one short sentence, what is NVIDIA's (NVDA) ticker from tracked companies?"
    );
    await page.locator("form[phx-submit='send_message'] button[type='submit']").click();

    // Wait until generation has clearly started (Stop and/or thinking/assistant).
    await expect(
      page.locator("#stop-generation, [data-role='thinking'], [data-role='assistant']").first()
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.locator("#conversations a[aria-current='page']")).toBeVisible({
      timeout: 15_000,
    });

    const activeHref = await page.locator("#conversations a[aria-current='page']").getAttribute("href");
    expect(activeHref).toMatch(/\/conversations\/\d+/);

    await page.locator("#menu-companies").click();
    await expect(page.locator("#add-company-button")).toBeVisible({ timeout: 15_000 });

    await page.locator("#menu-chat").click();
    await expect(page.locator("#conversations a[aria-current='page']")).toBeVisible({
      timeout: 15_000,
    });
    await expect(page.locator("#conversations a[aria-current='page']")).toHaveAttribute(
      "href",
      activeHref
    );

    // After remount, either still generating or the reply already finished —
    // both are valid if we did not lose the turn (no empty reset / error).
    await expect(
      page.locator("#stop-generation, [data-role='thinking'], [data-role='assistant']").first()
    ).toBeVisible({ timeout: 30_000 });

    await expect(page.locator("[data-role='assistant']").first()).toBeVisible({
      timeout: 120_000,
    });
    await expect(page.locator("[data-role='error']")).toHaveCount(0);
    await expect(
      page.locator("form[phx-submit='send_message'] textarea[name='text']:not([disabled])")
    ).toBeVisible({ timeout: 120_000 });
  });
});
