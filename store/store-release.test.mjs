import assert from "node:assert/strict";
import { test } from "node:test";
import { releaseVersion } from "./store-release.mjs";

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
