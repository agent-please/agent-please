# Agent Please Web

SvelteKit 3 / Svelte 5, strict TypeScript, and the Node adapter. Root tooling, image builds, and Kubernetes declarations remain outside this app.

## Home and session contract

The home page is the authenticated user's entry point for conversations. `src/routes/+page.server.ts` reads the session cookie and calls the Durable Object backend's `session.read` transition during load. When no valid session exists, the page renders sign-in and registration links. The signed-in home screen and sign-out use the same-origin transition proxy at `/user/<uuid>/transition`; `HomeSessionMachine` owns the sign-out request.

`AGENT_PLEASE_AUTH_API_URL` defaults to `http://localhost:8787` for local use. Production overrides it with the in-cluster `agent-please-durable-object` Service so the UI does not hairpin through public DNS and the Gateway. The browser never calls the transition backend directly. `AGENT_PLEASE_PUBLIC_API_URL` is the browser-reachable API base used for signaling WebSockets; production sets it to `https://api.agentp.lease`. Because the session cookie is host-only by default, production also sets `AGENT_PLEASE_SESSION_COOKIE_DOMAIN=agentp.lease` so the transition proxy scopes the session cookie to the parent domain and the browser can authenticate the API WebSocket. Leave the cookie domain unset locally.

When passing browser `fetch` through an actor's input, bind it to `globalThis`. Chrome rejects calls made with the input object as the receiver; Node-based mocks do not enforce that requirement.

## Public marketing and search

`/` renders the public, download-first landing page for signed-out visitors and the authenticated home for a valid session. `/billing` is the signed-in, read-only wallet and history surface; native iOS and Android apps own the App Store and Play Billing top-up flows. `BillingMachine.ts` loads the wallet and history through the same-origin transition proxy. `/install/macos`, `/install/linux`, and `/install/windows` serve the canonical daemon installers from the platform project directories to `curl`/`irm`. Browser requests that accept HTML redirect to the corresponding section of `/install`, which provides download buttons, terminal commands, and reconnect guidance; this is why the Devices empty-state link must not point at a raw installer script. `/install/macos/download` redirects to the latest signed and notarized `AgentPleaseDaemon-macOS.dmg`; the homepage's macOS card uses it, while the shell installer remains available at `/install/macos`. `src/lib/marketingContent.ts` is the single source for app-store URLs, capability copy, page dates, and the Agent P name story; the homepage, capability index, detail routes, and `sitemap.xml` derive from it. Keep store links pointed at the live listings. The hero links to the official badge row in the homepage download section: use one black App Store badge per layout, first in the row, and keep the Google Play badge at least as large, with a minimum height of 28px and an appropriate solid background. Preserve the artwork and dimensions from `static/store-badges/provenance.json`. `/investors` is an unlisted, `noindex,follow` direct-share page: keep it out of navigation, the homepage, and the sitemap so the public site stays product-first rather than promoting fundraising. Do not redirect crawlers away from the public product pages or require authentication for capability and trust pages. The name story carries the AP/PA, panda, please, and personal wordplay from `brand/AGENTS.md`; keep the joke in storytelling surfaces and leave core actions, permissions, and errors plain.

Prefer official, unmodified badges for standalone store download actions and
Agent Please-branded platform cards for direct daemon installer actions. Keep
inline and footer links as text when repeating imagery would violate badge
rules or disrupt navigation. Use the same daemon card treatment in the
signed-out homepage hero and download section. Use platform names to identify
compatibility; do not use the standalone Apple logo, Windows logo, or store
badges for direct downloads. Add desktop store links once listings are live;
keep those links separate from the daemon installers and follow the store's
badge limits for each layout. Match card sizes within each installer group
without stretching official store artwork. Check [Apple's badge guidelines](https://developer.apple.com/app-store/marketing/guidelines/),
[Google Play's badge guidelines](https://play.google.com/intl/en_us/badges/),
[Microsoft's trademark guidelines](https://www.microsoft.com/en-us/legal/intellectualproperty/trademarks),
and the [Linux Foundation's trademark guidance](https://www.linuxfoundation.org/legal/the-linux-mark)
before changing download branding.

PeerPush verifies the listing from a link in the signed-out HTML at `https://agentp.lease/`. Keep its badge in the homepage footer, not on signed-in or other public routes.

When a feature changes, update the relevant capability entry and its `updatedAt` value, and add a new entry when the feature is a distinct strength. Keep `status: 'available'` for shipped behavior, `status: 'preview'` for implemented but unreleased work, and `status: 'principle'` for product direction. Include the feature-specific Agent P still and motion study required by `../AGENTS.md`; the capability entry should reference the feature's own art rather than a generic mascot. Add standalone public routes to `src/routes/(marketing)/sitemap.xml/+server.ts`; private app routes belong in `static/robots.txt`, not the sitemap.

Every public page uses `SeoHead.svelte` for a unique title, description, canonical URL, Open Graph/Twitter metadata, and JSON-LD. The `(marketing)` route group prerenders public pages; the root remains server-rendered because it reads the session. `MarketingShell.svelte` owns public navigation and footer links, and `src/routes/+page.svelte` owns the signed-out landing page. Keep these public pages usable without JavaScript beyond the links and content, and validate their metadata and sitemap coverage in Playwright.

Public trust pages live at `/privacy`, `/terms`, `/support`, and `/account-deletion`. Their metadata comes from `legalPages` in `marketingContent.ts`, and all four are in `sitemap.xml` and the marketing footer. The account-deletion page is the store-required web resource: it links signed-in users to the real deletion flow and gives people who uninstalled the app a support path. Web, iOS, and Android settings link the public trust pages. Keep the policy aligned with the actual permissions, storage, provider routing, retention periods, and deletion behavior; do not add generic legal claims the product cannot support. Public copy must state the no-third-party-product-or-marketing-analytics position. Do not add a zero-data-retention provider claim until the migration is complete; the inline TODO lives in `durable-object/src/routes/user/_components/live/providerSelectionMachine.ts`.

## Live conversation

The authenticated home screen starts a full-duplex conversation through `LiveConversationMachine`. Session creation uses the existing `/user/<uuid>/transition` proxy with `live.session.requested`; there is no separate live API. Provider order and credential vending live in the User Durable Object.

`LiveConversationMachine.ts` owns the entire feature: conversation lifecycle, protocol parsing, provider fallback, transcripts, Web Audio capture/playback, the command-executing callback actor, and the relay WebSocket, AWS Bedrock, and WebRTC connection machines with their I/O effects. Transcript fragments from the same speaker form one bubble per turn; the transcript pane scrolls and follows the latest text while the start, mute, interrupt, and end controls stay pinned. Use [XState transitions](https://stately.ai/docs/transitions) for transport callbacks and teardown; do not mirror those phases in adapter flags or split the feature into helper/actor/port modules.

The live actor publishes Media Session metadata and registers `togglemicrophone`, `hangup`, and `stop` handlers where the browser supports them. These browser/OS controls send the same machine events as the in-page buttons; video-conferencing actions are limited to supporting Chromium surfaces (desktop Picture-in-Picture), so the in-page controls remain the fallback. The actor clears the metadata and handlers when the conversation ends.

Visual sharing uses the same machine/actor boundary. `getDisplayMedia()` starts screen sharing and `getUserMedia({ video })` starts camera sharing; the browser prompts on every screen-share attempt and requires transient user activation. The actor samples the selected `MediaStream` into a canvas at 1 FPS, encodes JPEG with `toBlob()`, and sends `input_video` frames over the relay transport. The machine context holds the active `MediaStream` for the preview; the actor owns the stream, video element, canvas, and frame timer, and stops them on source switch, track `ended`, transport teardown, or conversation end. Camera switching toggles `facingMode` between `environment` and `user`. The preview `<video>` uses a Svelte action that assigns `srcObject` only when the stream identity changes; a snapshot-wide `$effect` would clear and reassign it on every transcript/state update and flicker. Web capture is best-effort while the tab is active; unlike iOS, browsers do not provide a guaranteed background screen-capture mode.

Voice feedback uses the same live session. The agent calls the `submit_feedback` tool with a kind, title, and description; `LiveConversationScreen` opens `FeedbackDialog` for review, `FeedbackMachine` submits `feedback.submitted` through the authenticated transition proxy, and the resulting tool response returns to the provider so Agent P can confirm or report the upstream error. The same dialog is available from the live controls for manual feedback. `FeedbackMachine` owns kind, form, and submission state and never sees the GitHub credential. The dialog must offer bug report, feature request, and general feedback kinds and warn that the submission is posted as a public GitHub issue.

Transcripts persist through `ConversationStorageMachine`, which owns the active store. Managed storage is the default and uses the `agent-please-conversations` IndexedDB database keyed by `${userId}:${conversationId}`. The user may instead choose a working folder; the machine performs a one-time verified migration to `AgentPlease/conversations/<timestamp>-<slug>/.agent-please/` with `metadata.json` and an append-only `conversation.jsonl`, then uses that as the only active store. Permission loss requires reconnecting, never a silent fallback to managed storage. `FolderSharingMachine` owns temporary read/write folder grants for the active conversation; file tools operate directly in those folders and grants are forgotten when the conversation ends. `ConversationHandoffMachine` exports/imports a versioned `{manifest}` package for single-writer device handoff; it is not continuous sync.

The home screen shows the most recent conversations, `/conversations` lists recent-first history, and `/conversations/[conversationId]` renders the saved transcript with delete and continue actions. Continue passes the saved conversation to the live coordinator so the new provider session retains the same local ID, creation time, transcript, and artifact folder. Only bounded recent context is sent on `live.session.requested`; the old audio connection is not reused. `ConversationHistoryMachine.ts` owns list/detail/delete state; keep it separate from the live transport lifecycle.

## Devices

`/devices` and `/devices/[deviceId]` are the browser remote-control surface for
online daemons. The route files own their page UI. `_components/DevicesMachine.ts`
owns both the device list and the selected-device lifecycle: the signaling
WebSocket, presence, journal subscription, daemon-backed conversation
list/detail, follow-up turns, task snapshots, activity, reconnect, and ping
cadence. A conversation is a durable transcript containing multiple task runs;
the selected device stores it and resumes it after reconnect. The machine starts
only after the browser mounts so SSR never opens a socket. It filters presence to
`desktop` roles and sends targeted `agent.command` frames over the same protocol
as the mobile apps; the web client does not use the legacy direct-WebRTC
transport. Daemons that only support the legacy task protocol continue to show
the task UI.
Presence includes the daemon's display name and hostname. The list shows a
custom name as the primary label with the hostname beneath it; without a custom
name, the hostname is the primary label. The selected-device route shows the
`update_available` journal event with Update Now/Later actions, sends
`update_install` only after the user's confirmation, and renders
`update_installing`, `update_installed`, and `update_failed` while the daemon
downloads, verifies, replaces, and restarts. Reconnecting clears a completed
update's state and replays only update events that are still newer than the
running daemon. The device list shows "No daemons online" when presence is
empty and links to `/install` for both installation and reconnect guidance,
rather than implying an offline daemon was never installed.

## PWA

`static/manifest.webmanifest` declares the installable app, and `src/app.html` links it plus the Apple touch icon and standalone-mode metadata. The panda-face app icons are generated from the approved artwork in `brand/explorations/nano-banana-3-panda-face-icons-01/` into `static/icons/` and `static/apple-touch-icon.png`; regenerate them when the brand mark changes. The maskable icon keeps the face inside the safe zone.

`src/service-worker/index.ts` is a thin runtime adapter. `serviceWorkerMachine.ts` owns the per-event install, activate, and fetch decisions as states and guards, with cache and network effects injected as ports. It precaches build output and static assets, serves cached assets first, uses the network for navigations, and falls back to `static/offline.html` when offline. It does not cache transition or authenticated HTML responses.

The service worker has its own `tsconfig.json` extending `$app/tsconfig/service-worker`; the root `tsconfig.json` excludes `src/service-worker`. Run `npx tsc --noEmit -p src/service-worker/tsconfig.json` when changing it. Service workers are bundled only for production, so validate the PWA against `npm run build` + `node build`, not the dev server.

## State and component organization

All state in JS/TS uses XState with `@xstate/svelte`, not only complex flows. Any value that changes over time belongs in a machine; components read `$snapshot` and send events. Side effects such as WebAuthn ceremonies and HTTP transition calls live inside machine actors. Do not add standalone API-client modules.

Machine types belong in `setup({ types: ... })`: declare context, input, events, and actor contracts there, and derive `SnapshotFrom`, `EventFromLogic`, and `ActorRefFrom` from the machine. The machine is the single source of truth for its own types. One all-encompassing machine owns each lifecycle and its active resources; share that actor through Svelte context and have consumers send events to it. Do not create independent resolvers, singletons, caches, or wrappers that decide the active resource outside the machine. Actor implementations stay inline in `setup({ actors })` unless a genuinely reusable pure calculation needs its own tests.

A cluster of mutable variables kept consistent by functions, or functions whose main job is to mutate those variables, is an unmodelled state machine. Replace it with states, events, payloads, and context. Prefer message passing between machines and actors over shared mutable flags, and never duplicate state in an actor or resource object.

SvelteKit server code follows the same rule. `+page.server.ts` and `+server.ts` files are thin actor adapters: they create the machine, wait for its final output, and return or throw it. Route-local machines own cache headers, request construction, response validation, and response mapping. `src/lib/HomePageLoadMachine.ts` and `src/lib/TransitionProxyMachine.ts` are the shared examples. Pure guards and validators remain plain functions.

Page-level screens live in the route files themselves, not in components. The home screen is `src/routes/+page.svelte`; its sign-out machine is shared with Settings and lives flat in `src/lib/HomeSessionMachine.ts`. The signed-in destinations are `/live`, `/devices`, `/link-device`, and `/settings`, grouped under `src/routes/(app)/` so a shared layout load can require a session and redirect signed-out visitors to `/login`. `src/lib/shared-components/organisms/AppShell.svelte` provides the responsive signed-in header and primary navigation; do not replace it with mobile-style back stacks. The auth screen is the route-group layout `src/routes/(auth)/+layout.svelte`, shared by `/login`, `/register`, and `/link`; its state machines live beside that layout in `src/routes/(auth)/_components/`. Navigate between screens with real anchors and URLs, and let the browser own back/forward history. Use the extra desktop width with multi-column layouts and keep the navigation usable at narrow widths.

The auth route reads `$snapshot` directly: `$snapshot.matches(...)` selects UI, `$snapshot.hasTag('busy')` drives busy state, and `$snapshot.context` supplies values. Do not derive a parallel `currentStateName`/`nestedState`/`isBusy` view model. Machine states carry the `busy` tag. Offline previews pass real machine snapshots created with `passkeyMachine.resolveState(...)` and `createInitialPasskeyContext(...)`; they do not maintain a second state representation.

State machines and their tests live beside the page or component that calls them. A route-specific machine and test belong in that route's `_components/` folder, not in `lib/`; for example, `LiveConversationScreen.svelte` and its subcomponents live in `src/routes/(app)/live/_components/`, and the auth layout's machines live in `src/routes/(auth)/_components/`. If multiple unrelated pages call the same machine, it is shared code: keep it as a flat file directly in `src/lib/` with its test beside it, as with `src/lib/ConversationStorageMachine.ts`. Do not create feature subfolders such as `src/lib/conversation/` or `src/lib/auth/`; `src/lib/` holds flat shared modules and assets used by multiple pages. Shared UI belongs in `src/lib/shared-components/`, organized by atomic design (`atoms/`, `molecules/`, and `organisms/` when needed). `src/lib/authTypes.ts` contains shared type-only declarations. `/previews` renders the offline fixtures in development only.

`src/lib/assets/agent-please-mark.svg` and `favicon.svg` are symlinks into `brand/logo/`. Keep them as symlinks rather than copying the artwork. Vite's dev server allows the parent directory in `vite.config.ts`; the Docker builder copies `brand/` to `/brand/` so the same links resolve during image builds.

`Dockerfile.buildkit` builds from this repository root by default (`APP_ROOT=.`). The cluster's Shipwright Build uses the same file. The cluster repo's local image task passes `APP_ROOT=apps/agent-please` so its monorepo build context resolves the submodule paths. `Dockerfile.buildkit.dockerignore` carries explicit exclusions for both context layouts; keep paths explicit rather than using broad globs.

Primary Agent P artwork is 3D. `static/agent-p/` contains optimized WebP exports from `brand/explorations/nano-banana-3-poses-01/` and `nano-banana-3-playful-01/`, and `src/lib/agentPArt.ts` is the single source for their URLs and alt text. Use these renders for heroes, cards, and product storytelling; keep flat SVG for the brand mark, favicons, and product icons. Regenerate the exports when the approved pose set changes, and keep iOS/Android exports on the same poses.

Use native system font stacks; do not serve or fetch font files. Panda Jade is the web default: pale sage in light mode, neutral charcoal with jade accents in dark mode. Plum remains available for comparison on the development-only `/previews` page.

## Passkey frontend

`/login`, `/register`, and `/link` share one XState passkey machine. The primary action tries discoverable login. If the browser returns no assertion, the machine offers account creation or device linking. Account creation generates the UUID and profile values; no profile form is shown. Registration creates a session directly, so a newly registered user lands on the home screen.

Device linking uses a short-lived word code or QR code generated by an authenticated device. The new device claims the code through the pairing actor, creates a passkey for the same user, and receives a session. The QR payload is a `/link#code=...` URL; the fragment keeps the code out of HTTP requests and logs. The new device can also paste the words or scan the QR with its camera. `QrScannerMachine` owns the camera lifecycle (`requestingPermission`, `scanning`, and final `detected`/`failed` states); the Svelte action only hands the mounted `<video>` element to the machine. The Playwright regression uses a fake `MediaStream`, verifies the scanner reaches `readingQrCode`, and verifies cancellation stops every camera track.

The same-origin transition proxies at `src/routes/user/[userId]/transition/+server.ts` and `src/routes/pairing/[pairingId]/transition/+server.ts` share `src/lib/TransitionProxyMachine.ts`, which forwards requests to the backend and preserves `Set-Cookie`. The browser never treats a WebAuthn assertion as a verified login; only successful `login.completed`, `registration.completed`, or `pairing.completed` responses enter the authenticated state.

`/settings` edits one account name that is written to both WebAuthn `user.name` and `user.displayName` without adding a profile step to registration. The value is a friendly account label, not a uniqueness key; the stable user handle and credential ID identify the account and passkey. `AccountSettingsMachine` saves through `account.profile.update` and then invokes `signalWebAuthnAccountMetadata`, which calls `PublicKeyCredential.signalCurrentUserDetails()` where supported. The signal is best-effort and account-wide, keyed by the stable user handle; it is not a per-passkey rename, and the UI must not promise that a provider will update its chooser. Account deletion is a confirmed `account.delete` flow: the backend deletes the account and clears the session cookie, then the client removes that user's IndexedDB conversations and continuation context and shows a signed-out completion state. Settings uses query-linked section navigation (`?section=account`, `conversations`, `devices`, `support`, or `danger`) so only one group is visible at a time; keep the links as real anchors so deep links and browser back/forward work.

`/desktop/sign-in` reuses the auth layout for native-app browser handoff. `DesktopHandoffMachine` validates the app's state/PKCE/redirect parameters, creates a handoff through the same-origin `/desktop/handoff` proxy, waits for the passkey machine when the browser has no session, and returns a one-time code to the app's custom scheme or loopback callback. The callback must preserve the app's state. Never put a session token in that URL.

`src/routes/.well-known/assetlinks.json/+server.ts` declares both Android application IDs for app links and passkeys: the release ID and the `.debug` suffix used by Android Studio. Keep both package names and their shared signing-certificate fingerprints aligned with the Android app; include the debug keystore, upload fingerprint, and every active Play App Signing fingerprint.

On narrow screens, `/settings` shows the category list; a section link opens
only its detail with a Back to Settings link. On wide screens, the same
navigation stays alongside the detail, with Account shown by default.

## Build and runtime

Sign out is exposed in Settings under Devices and session, not on Home.

The live transcript and saved history show tool activity inline. Activity is
recorded from tool dispatch and results, not from model narration, and excludes
arguments and file contents. `save_artifact` creates new files; `update_artifact`
replaces the contents of an existing file in the same conversation's artifact folder.
Live and saved transcripts use the same message bubbles and compact tool rows;
saved conversations open at the latest message, then leave scrolling to the reader.
On web, the transcript's Svelte attachment sets its initial offset on mount.
Device linking is also in Settings under Devices and session. A `save_artifact` call targets the
current conversation’s `artifacts/` folder. If working storage is not available,
ask in context before opening the directory picker. Managed storage does not
hold artifacts; browsers without a directory picker offer a download instead.

From this directory: `npm ci`, `npm run check`, `npm test`, `npm run build`.
From the repository root: `mise run agent-please-web-checks`, `mise run agent-please-web-watch`, `mise run agent-please-web-run`, `mise run agent-please-web-image`, and `mise run agent-please-web-validate`.

`agent-please-web-watch` starts the Vite dev server as the `agent-please-web-dev` daemon on port 5173. `agent-please-web-run` starts the production build as the `agent-please-web` daemon on port 8082. Manage both with `mise daemons ls`, `mise daemons logs <name>`, `mise daemons restart <name>`, and `mise daemons stop <name>`; do not launch them with ad-hoc background shell commands.

`npm run test:browser` builds first through its task and runs Playwright against the local SvelteKit server. The passkey suite covers mocked transition responses and a real Chromium virtual-authenticator WebAuthn ceremony. The live-conversation suite uses a cookie-gated local auth fixture and a fake relay socket to verify one bubble per speaker turn, transcript autoscroll, pinned controls, and screen/camera preview controls with camera switching. Browser media APIs are stubbed with canvas capture streams; unit tests cover the `input_video` relay payload and visual state-machine commands. The conversation-history suite verifies IndexedDB persistence, recent-first history, transcript detail, continuation context on the next `live.session.requested`, and deletion. The account-settings suite verifies the metadata save request, the best-effort WebAuthn signal payload, server-error presentation, and the confirmed account-deletion flow. The PWA suite verifies the manifest, icons, service worker registration, and offline fallback. Set `PLAYWRIGHT_BASE_URL` only when intentionally testing an existing server. Production runs `node build` with `HOST`, `PORT`, `ORIGIN`, and `AGENT_PLEASE_AUTH_API_URL`.

The production namespace has no Pod Security enforcement because Shipwright's BuildKit pods need unconfined AppArmor and seccomp profiles. The application container itself remains restricted-compatible.
