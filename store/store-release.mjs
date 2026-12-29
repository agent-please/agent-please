#!/usr/bin/env node

import { execFileSync } from "node:child_process";
import { createSign } from "node:crypto";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const APPLE_APP_ID = "6846977567";
const PLAY_PACKAGE_NAME = "com.atmzaiinformationtechnologyltd.agentplease";
const DEFAULT_THINKING_AZURE_ENDPOINT =
  "https://saikat-1984-resource.services.ai.azure.com/openai/v1";
const DEFAULT_THINKING_AZURE_DEPLOYMENT = "gpt-6.2-sol";
const DEFAULT_THINKING_AZURE_SCOPE = "https://ai.azure.com/.default";

function requiredEnvironment(name) {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`${name} is required.`);
  return value;
}

function git(arguments_) {
  return execFileSync("git", arguments_, {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
}

function base64Url(value) {
  return Buffer.from(value).toString("base64url");
}

function signJwt(header, payload, privateKey) {
  const encodedHeader = base64Url(JSON.stringify(header));
  const encodedPayload = base64Url(JSON.stringify(payload));
  const signer = createSign("RSA-SHA256");
  signer.update(`${encodedHeader}.${encodedPayload}`);
  signer.end();
  return `${encodedHeader}.${encodedPayload}.${signer.sign(privateKey, "base64url")}`;
}

async function request(url, { method = "GET", token, body, headers = {} } = {}) {
  const response = await fetch(url, {
    method,
    headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(body === undefined ? {} : { "content-type": "application/json" }),
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) {
    throw new Error(`${method} ${url} failed with HTTP ${response.status}: ${text}`);
  }
  return text ? JSON.parse(text) : {};
}

async function playAccessToken() {
  const credentials = JSON.parse(requiredEnvironment("PLAY_SERVICE_ACCOUNT_JSON"));
  const now = Math.floor(Date.now() / 1000);
  const assertion = signJwt(
    { alg: "RS256", typ: "JWT" },
    {
      iss: credentials.client_email,
      scope: "https://www.googleapis.com/auth/androidpublisher",
      aud: credentials.token_uri,
      iat: now,
      exp: now + 3600,
    },
    credentials.private_key
  );
  const response = await fetch(credentials.token_uri, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const text = await response.text();
  if (!response.ok) {
    throw new Error(`Play access-token exchange failed with HTTP ${response.status}: ${text}`);
  }
  const payload = JSON.parse(text);
  if (typeof payload.access_token !== "string") {
    throw new Error(`Play access-token response was invalid: ${text}`);
  }
  return payload.access_token;
}

async function androidReleasedVersion() {
  const token = await playAccessToken();
  const edit = await request(
    `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${PLAY_PACKAGE_NAME}/edits`,
    { method: "POST", token, body: {} }
  );
  try {
    const track = await request(
      `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${PLAY_PACKAGE_NAME}/edits/${edit.id}/tracks/production`,
      { token }
    );
    const versions = (track.releases ?? [])
      .filter((release) => release.status !== "draft")
      .flatMap((release) => release.versionCodes ?? [])
      .map((version) => Number(version))
      .filter(Number.isFinite);
    return versions.length > 0 ? String(Math.max(...versions)) : "";
  } finally {
    await request(
      `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${PLAY_PACKAGE_NAME}/edits/${edit.id}`,
      { method: "DELETE", token }
    ).catch(() => {});
  }
}

function appStoreToken() {
  const keyId = requiredEnvironment("APP_STORE_CONNECT_API_KEY_ID");
  const issuerId = requiredEnvironment("APP_STORE_CONNECT_API_ISSUER_ID");
  const privateKey = process.env.APP_STORE_CONNECT_API_PRIVATE_KEY?.trim()
    ? process.env.APP_STORE_CONNECT_API_PRIVATE_KEY
    : readFileSync(requiredEnvironment("APP_STORE_CONNECT_API_KEY_PATH"), "utf8");
  const now = Math.floor(Date.now() / 1000);
  const encodedHeader = base64Url(JSON.stringify({ alg: "ES256", kid: keyId, typ: "JWT" }));
  const encodedPayload = base64Url(
    JSON.stringify({
      iss: issuerId,
      iat: now,
      exp: now + 1200,
      aud: "appstoreconnect-v1",
    })
  );
  const signer = createSign("SHA256");
  signer.update(`${encodedHeader}.${encodedPayload}`);
  signer.end();
  const signature = signer.sign(
    { key: privateKey, dsaEncoding: "ieee-p1363" },
    "base64url"
  );
  return `${encodedHeader}.${encodedPayload}.${signature}`;
}

async function appStoreRequest(path, options = {}) {
  const url = path.startsWith("https://")
    ? path
    : `https://api.appstoreconnect.apple.com${path}`;
  return request(url, { ...options, token: appStoreToken() });
}

async function appStoreVersions() {
  const versions = [];
  let path = `/v1/apps/${APPLE_APP_ID}/appStoreVersions?limit=200`;
  while (path) {
    const page = await appStoreRequest(path);
    versions.push(...(page.data ?? []));
    path = page.links?.next ?? "";
  }
  return versions;
}

async function iosReleasedVersion() {
  const versions = await appStoreVersions();
  const released = versions
    .filter((version) =>
      ["READY_FOR_SALE", "READY_FOR_DISTRIBUTION"].includes(
        version.attributes?.appStoreState
      )
    )
    .sort((left, right) =>
      String(right.attributes?.createdDate ?? "").localeCompare(
        String(left.attributes?.createdDate ?? "")
      )
    );
  return released[0]?.attributes?.versionString ?? "";
}

function releaseTagCandidates(platform, version) {
  return [
    `${platform}-v${version}`,
    `${platform}-${version}`,
    `v${version}`,
  ];
}

function findReleaseBase(platform, version) {
  for (const candidate of releaseTagCandidates(platform, version)) {
    try {
      git(["rev-parse", "--verify", "--quiet", `refs/tags/${candidate}`]);
      return candidate;
    } catch {
      continue;
    }
  }
  // A release N is built before the workflow advances VERSION to N+1.
  // Anchor the next release's notes at that later boundary, not at release N's own version-bump commit.
  const nextVersion = Number(version) + 1;
  if (!Number.isInteger(nextVersion)) {
    throw new Error(`Cannot find the release boundary after ${platform} version ${version}.`);
  }
  const matches = git([
    "log",
    "--all",
    "--format=%H%x09%s",
    "--grep=^chore: prepare version ",
  ])
    .split("\n")
    .map((line) => line.split("\t"))
    .filter(([, subject]) =>
      new RegExp(`^chore: prepare version ${nextVersion}(\\D|$)`).test(subject ?? "")
    );
  if (matches.length === 0) {
    throw new Error(
      `Could not find the release boundary after ${platform} version ${version}. Create the next release tag first.`
    );
  }
  return matches[0][0];
}

function commitSubjects(platform, tag, previousVersion) {
  const range = previousVersion
    ? `${findReleaseBase(platform, previousVersion)}..${tag}`
    : tag;
  const output = git([
    "log",
    "--no-merges",
    "--max-count=200",
    "--format=%h %s",
    range,
  ]);
  return output
    .split("\n")
    .map((line) => line.trim())
    .filter(Boolean)
    .filter((line) => !line.includes(" chore: prepare version "));
}

async function thinkingAccessToken() {
  const tenantId = requiredEnvironment("THINKING_AZURE_TENANT_ID");
  const response = await fetch(
    `https://login.microsoftonline.com/${encodeURIComponent(tenantId)}/oauth2/v2.0/token`,
    {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        client_id: requiredEnvironment("THINKING_AZURE_CLIENT_ID"),
        client_secret: requiredEnvironment("THINKING_AZURE_CLIENT_SECRET"),
        grant_type: "client_credentials",
        scope:
          process.env.THINKING_AZURE_SCOPE?.trim() || DEFAULT_THINKING_AZURE_SCOPE,
      }),
    }
  );
  const text = await response.text();
  if (!response.ok) {
    throw new Error(`Thinking-model token exchange failed with HTTP ${response.status}: ${text}`);
  }
  const payload = JSON.parse(text);
  if (typeof payload.access_token !== "string") {
    throw new Error(`Thinking-model token response was invalid: ${text}`);
  }
  return payload.access_token;
}

function responseText(payload) {
  if (typeof payload.output_text === "string") return payload.output_text;
  return (payload.output ?? [])
    .filter((item) => item.type === "message")
    .flatMap((item) => item.content ?? [])
    .filter((content) => content.type === "output_text")
    .map((content) => content.text)
    .filter((text) => typeof text === "string")
    .join("\n");
}

function limitCharacters(value, maximum) {
  const characters = Array.from(value);
  return characters.length <= maximum
    ? value
    : `${characters.slice(0, maximum - 1).join("").trimEnd()}…`;
}

function appStoreWhatsNew(notes) {
  return notes
    .replace(/[#*0-9]\uFE0F?\u20E3|\p{Extended_Pictographic}|\p{Emoji_Presentation}|\p{Emoji_Modifier}|[\u200D\uFE0F\u{E0020}-\u{E007F}]/gu, "")
    .split("\n")
    .map((line) => line.trim().replace(/^([-•])\s*/, "$1 ").trimEnd())
    .filter((line) => line && line !== "•" && line !== "-")
    .join("\n");
}

async function generateReleaseNotes(platform, version, commits) {
  if (commits.length === 0) return platform === "ios"
    ? "• Bug fixes and improvements"
    : "• ✨ Bug fixes and improvements";
  const endpoint = (
    process.env.THINKING_AZURE_ENDPOINT?.trim() ||
    DEFAULT_THINKING_AZURE_ENDPOINT
  ).replace(/\/+$/, "");
  const deployment =
    process.env.THINKING_AZURE_DEPLOYMENT?.trim() ||
    DEFAULT_THINKING_AZURE_DEPLOYMENT;
  const token = await thinkingAccessToken();
  const payload = await request(`${endpoint}/responses`, {
    method: "POST",
    token,
    body: {
      model: deployment,
      input: [
        {
          role: "system",
          content: [
            {
              type: "input_text",
              text:
                "You write concise mobile app release notes. Return only 3 to 6 bullet lines, no heading. " +
                (platform === "ios" ? "Use plain text without emoji. " : "Start each bullet with an emoji. ") +
                "Use at most 450 characters total. Omit chores, dependency updates, CI, documentation, and internal refactors. Never invent changes.",
            },
          ],
        },
        {
          role: "user",
          content: [
            {
              type: "input_text",
              text: `App: Agent Please\nPlatform: ${platform}\nVersion: ${version}\nCommits:\n${commits.join("\n")}`,
            },
          ],
        },
      ],
      max_output_tokens: 1000,
    },
  });
  const generated = responseText(payload)
    .split("\n")
    .map((line) => line.trim())
    .filter(Boolean)
    .map((line) => line.replace(/^[-•]\s*/, ""))
    .map((line) => `• ${line}`)
    .join("\n")
    .trim();
  if (!generated) throw new Error("The thinking model returned no release notes.");
  return limitCharacters(generated, 500);
}

async function notesCommand(platform, tag, version) {
  const previousVersion =
    process.env.RELEASE_NOTES_PREVIOUS_VERSION?.trim() ||
    (platform === "android"
      ? await androidReleasedVersion()
      : await iosReleasedVersion());
  const commits = commitSubjects(platform, tag, previousVersion);
  return generateReleaseNotes(platform, version, commits);
}

async function appStoreLocalizations(versionId) {
  const response = await appStoreRequest(
    `/v1/appStoreVersions/${versionId}/appStoreVersionLocalizations`
  );
  return response.data ?? [];
}

async function ensureLocalization(versionId, locale, sourceLocalization, notes) {
  const localizations = await appStoreLocalizations(versionId);
  const existing = localizations.find(
    (localization) => localization.attributes?.locale === locale
  );
  const source = sourceLocalization?.attributes ?? {};
  const attributes = {
    locale,
    whatsNew: notes,
    ...(source.description ? { description: source.description } : {}),
    ...(source.keywords ? { keywords: source.keywords } : {}),
    ...(source.marketingUrl ? { marketingUrl: source.marketingUrl } : {}),
    ...(source.promotionalText
      ? { promotionalText: source.promotionalText }
      : {}),
    ...(source.supportUrl ? { supportUrl: source.supportUrl } : {}),
  };
  if (existing) {
    await appStoreRequest(`/v1/appStoreVersionLocalizations/${existing.id}`, {
      method: "PATCH",
      body: {
        data: {
          type: "appStoreVersionLocalizations",
          id: existing.id,
          attributes: { whatsNew: notes },
        },
      },
    });
    return;
  }
  await appStoreRequest("/v1/appStoreVersionLocalizations", {
    method: "POST",
    body: {
      data: {
        type: "appStoreVersionLocalizations",
        attributes,
        relationships: {
          appStoreVersion: {
            data: { type: "appStoreVersions", id: versionId },
          },
        },
      },
    },
  });
}

async function findAppStoreBuild(version) {
  const deadline = Date.now() + 30 * 60 * 1000;
  while (Date.now() < deadline) {
    const response = await appStoreRequest(
      `/v1/builds?filter[app]=${APPLE_APP_ID}&filter[version]=${encodeURIComponent(version)}&limit=1&sort=-uploadedDate`
    );
    const build = response.data?.[0];
    if (build) {
      const state = build.attributes?.processingState;
      if (state === "VALID") return build;
      if (state === "FAILED" || state === "INVALID") {
        throw new Error(`App Store build ${version} is ${state}.`);
      }
    }
    await new Promise((resolve) => setTimeout(resolve, 10_000));
  }
  throw new Error(`Timed out waiting for App Store build ${version} to process.`);
}

async function iosSubmitCommand(version, releaseNotes) {
  const notes = appStoreWhatsNew(releaseNotes);
  if (!notes) throw new Error("Release notes are empty.");
  const versions = await appStoreVersions();
  const existing = versions.find(
    (candidate) => candidate.attributes?.versionString === version
  );
  const editableStates = new Set([
    "PREPARE_FOR_SUBMISSION",
    "DEVELOPER_REJECTED",
    "METADATA_REJECTED",
    "REJECTED",
    "INVALID_BINARY",
  ]);
  if (existing && !editableStates.has(existing.attributes?.appStoreState)) {
    throw new Error(
      `App Store version ${version} is ${existing.attributes?.appStoreState} and cannot be edited.`
    );
  }
  const build = await findAppStoreBuild(version);
  const source = versions
    .filter((candidate) => candidate.id !== existing?.id)
    .sort((left, right) =>
      String(right.attributes?.createdDate ?? "").localeCompare(
        String(left.attributes?.createdDate ?? "")
      )
    )[0];
  let versionId = existing?.id;
  if (!versionId) {
    const created = await appStoreRequest("/v1/appStoreVersions", {
      method: "POST",
      body: {
        data: {
          type: "appStoreVersions",
          attributes: {
            platform: "IOS",
            versionString: version,
            releaseType: "AFTER_APPROVAL",
            copyright:
              source?.attributes?.copyright ||
              `${new Date().getUTCFullYear()} ATMZ AI`,
          },
          relationships: {
            app: { data: { type: "apps", id: APPLE_APP_ID } },
          },
        },
      },
    });
    versionId = created.data.id;
  } else if (existing.attributes?.releaseType !== "AFTER_APPROVAL") {
    await appStoreRequest(`/v1/appStoreVersions/${versionId}`, {
      method: "PATCH",
      body: {
        data: {
          type: "appStoreVersions",
          id: versionId,
          attributes: { releaseType: "AFTER_APPROVAL" },
        },
      },
    });
  }
  const sourceLocalizations = source
    ? await appStoreLocalizations(source.id)
    : [];
  const sourceLocalization =
    sourceLocalizations.find(
      (localization) => localization.attributes?.locale === "en-US"
    ) ?? sourceLocalizations[0];
  const locale = sourceLocalization?.attributes?.locale ?? "en-US";
  await ensureLocalization(versionId, locale, sourceLocalization, notes);
  await appStoreRequest(`/v1/appStoreVersions/${versionId}/relationships/build`, {
    method: "PATCH",
    body: { data: { type: "builds", id: build.id } },
  });
  process.stdout.write(
    `App Store version ${version} is ready for review in App Store Connect (${versionId}).\n`
  );
}

function releaseVersion(tag) {
  const match = /^(android|ios)-v?(\d+)$/.exec(tag);
  if (!match) {
    throw new Error(
      `Release tag must be android-v<VERSION> or ios-v<VERSION>: ${tag}`
    );
  }
  return match[2];
}

async function main() {
  const [command, ...arguments_] = process.argv.slice(2);
  if (command === "release-version") {
    const [tag] = arguments_;
    if (!tag) throw new Error("release-version requires a release tag.");
    process.stdout.write(`${releaseVersion(tag)}\n`);
    return;
  }
  if (command === "previous-version") {
    const platform = arguments_[0];
    if (platform !== "android" && platform !== "ios") {
      throw new Error("previous-version requires android or ios.");
    }
    process.stdout.write(
      `${platform === "android" ? await androidReleasedVersion() : await iosReleasedVersion()}\n`
    );
    return;
  }
  if (command === "notes") {
    const [platform, tag, version] = arguments_;
    if (!["android", "ios"].includes(platform) || !tag || !version) {
      throw new Error("notes requires a platform, tag, and version.");
    }
    process.stdout.write(`${await notesCommand(platform, tag, version)}\n`);
    return;
  }
  if (command === "ios-submit") {
    const [version, notesPath] = arguments_;
    if (!version || !notesPath) {
      throw new Error("ios-submit requires a version and release-notes file.");
    }
    await iosSubmitCommand(version, readFileSync(notesPath, "utf8"));
    return;
  }
  throw new Error(
    "Usage: store-release.mjs release-version <tag> | previous-version <android|ios> | notes <android|ios> <tag> <version> | ios-submit <version> <notes-file>"
  );
}

const isDirectExecution =
  process.argv[1] !== undefined &&
  import.meta.url === pathToFileURL(process.argv[1]).href;

if (isDirectExecution) {
  main().catch((error) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  });
}

export { appStoreWhatsNew, iosSubmitCommand, releaseVersion };
