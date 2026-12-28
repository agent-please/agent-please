import assert from "node:assert/strict";
import { test } from "node:test";
import { appStoreWhatsNew, releaseVersion } from "./store-release.mjs";

test("iOS What's New removes the emoji Apple rejected while keeping the text", () => {
  assert.equal(
    appStoreWhatsNew("• 💬 Improved History\n• 📜 📁 Shared folders\n• 🎙️ ⚙️ Réglages in version 66\n• 🇮🇳 1️⃣ 👩🏽‍💻"),
    "• Improved History\n• Shared folders\n• Réglages in version 66",
  );
  assert.equal(appStoreWhatsNew("• 💬\n• ⚙️"), "");
});

test("Android release tags resolve to their numeric version", () => {
  assert.equal(releaseVersion("android-v63"), "63");
  assert.equal(releaseVersion("android-63"), "63");
});

test("iOS release tags resolve to their numeric version", () => {
  assert.equal(releaseVersion("ios-v63"), "63");
  assert.equal(releaseVersion("ios-63"), "63");
});

test("unrelated tags are rejected", () => {
  assert.throws(() => releaseVersion("v63"), /android-v<VERSION>/);
  assert.throws(() => releaseVersion("android-v"), /android-v<VERSION>/);
  assert.throws(() => releaseVersion("android-v63-rc1"), /android-v<VERSION>/);
});
