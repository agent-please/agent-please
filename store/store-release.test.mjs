import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { test } from "node:test";
import { appStoreWhatsNew, iosSubmitCommand, releaseVersion } from "./store-release.mjs";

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

for (const existingReleaseType of [undefined, "MANUAL", "AFTER_APPROVAL"]) {
  test(`iOS draft releases after approval (${existingReleaseType ?? "new version"})`, async (testContext) => {
    const { privateKey } = generateKeyPairSync("ec", {
      namedCurve: "prime256v1",
      privateKeyEncoding: { type: "pkcs8", format: "pem" },
    });
    for (const [name, value] of Object.entries({
      APP_STORE_CONNECT_API_KEY_ID: "test-key",
      APP_STORE_CONNECT_API_ISSUER_ID: "test-issuer",
      APP_STORE_CONNECT_API_PRIVATE_KEY: privateKey,
    })) {
      const original = process.env[name];
      testContext.after(() => {
        if (original === undefined) delete process.env[name];
        else process.env[name] = original;
      });
      process.env[name] = value;
    }

    const versionPath = "/v1/appStoreVersions/version-67";
    const requests = [];
    testContext.mock.method(globalThis, "fetch", async (url, options) => {
      const { pathname } = new URL(url);
      const body = options.body === undefined ? undefined : JSON.parse(options.body);
      requests.push({ pathname, method: options.method, body });
      switch (`${options.method} ${pathname}`) {
        case "GET /v1/apps/6846977567/appStoreVersions":
          return Response.json({ data: existingReleaseType ? [{
            id: "version-67",
            attributes: {
              versionString: "67",
              appStoreState: "PREPARE_FOR_SUBMISSION",
              releaseType: existingReleaseType,
            },
          }] : [] });
        case "GET /v1/builds":
          return Response.json({ data: [{ id: "build-67", attributes: { processingState: "VALID" } }] });
        case "POST /v1/appStoreVersions":
          return Response.json({ data: { id: "version-67" } });
        case `PATCH ${versionPath}`:
        case `PATCH ${versionPath}/relationships/build`:
        case "POST /v1/appStoreVersionLocalizations":
          return new Response(null, { status: 204 });
        case `GET ${versionPath}/appStoreVersionLocalizations`:
          return Response.json({ data: [] });
        default:
          assert.fail(`Unexpected App Store request: ${options.method} ${pathname}`);
      }
    });

    await iosSubmitCommand("67", "Release notes");

    const versionWrites = requests.filter(({ method, pathname }) =>
      method !== "GET" && [versionPath, "/v1/appStoreVersions"].includes(pathname)
    );
    assert.deepEqual(versionWrites.map(({ method, pathname, body }) => ({
      method, pathname, releaseType: body.data.attributes.releaseType,
    })), existingReleaseType === "AFTER_APPROVAL" ? [] : [{
      method: existingReleaseType ? "PATCH" : "POST",
      pathname: existingReleaseType ? versionPath : "/v1/appStoreVersions",
      releaseType: "AFTER_APPROVAL",
    }]);
    if (existingReleaseType === "MANUAL") {
      assert.deepEqual(versionWrites[0].body, { data: {
        type: "appStoreVersions", id: "version-67", attributes: { releaseType: "AFTER_APPROVAL" },
      } });
    }
  });
}
