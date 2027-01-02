<script lang="ts">
  import SeoHead from '#lib/shared-components/organisms/SeoHead.svelte';
</script>

<SeoHead
  title="Install Agent Please Daemon"
  description="Install Agent Please Daemon on macOS, Linux, or Windows and control long-running work from your signed-in devices."
  path="/install"
/>

<main class="install-page">
  <header>
    <p class="eyebrow">Long-running work, on your computer</p>
    <h1>Install Agent Please Daemon</h1>
    <p class="lede">
      The daemon runs with your user permissions on a computer you leave
      signed in. After installation, it appears under Devices on the web,
      iPhone, and Android.
    </p>
  </header>

  <section id="macos" aria-labelledby="macos-heading">
    <h2 id="macos-heading">macOS</h2>
    <p>macOS 14 or later on Apple Silicon. The installer signs you in, approves remote control, and installs the menu-bar status app.</p>
    <a class="primary-link" href="/install/macos/download">Download for macOS</a>
    <details>
      <summary>Terminal installation</summary>
      <pre><code>curl -fsSL https://agentp.lease/install/macos | sh</code></pre>
    </details>
  </section>

  <section id="linux" aria-labelledby="linux-heading">
    <h2 id="linux-heading">Linux</h2>
    <p>Install the per-user service, complete browser sign-in, and approve remote control. The installer asks for sudo to register the service.</p>
    <pre><code>curl -fsSL https://agentp.lease/install/linux | sh</code></pre>
  </section>

  <section id="windows" aria-labelledby="windows-heading">
    <h2 id="windows-heading">Windows</h2>
    <p>Run PowerShell to install the per-user logon task, complete browser sign-in, and approve remote control.</p>
    <pre><code>powershell -ExecutionPolicy Bypass -Command "irm https://agentp.lease/install/windows | iex"</code></pre>
  </section>

  <section id="reconnect" aria-labelledby="reconnect-heading">
    <h2 id="reconnect-heading">Already installed?</h2>
    <p>
      If the daemon was online before, open its status icon in the macOS menu
      bar and choose <strong>Reconnect</strong>. If the icon is hidden on
      macOS 26 or later, allow Agent Please Daemon Status under
      <strong>System Settings → Menu Bar</strong>.
    </p>
    <p>
      The menu also shows the daemon version, connection state, last error,
      active tasks, and available updates.
    </p>
  </section>
</main>

<style>
  .install-page {
    width: min(52rem, calc(100% - 2.5rem));
    margin: 0 auto;
    padding: 3rem 0 5rem;
  }

  .install-page h1 {
    margin: 0.25rem 0 1rem;
    font-size: clamp(2rem, 5vw, 3rem);
  }

  .lede {
    max-width: 42rem;
    color: var(--muted-text-color);
    line-height: 1.65;
  }

  .install-page section {
    margin-top: 2rem;
    padding: 1.5rem;
    border: 1px solid var(--border-color);
    border-radius: 1rem;
    background: var(--card-background);
    scroll-margin-top: 6rem;
  }

  .install-page section p {
    line-height: 1.6;
  }

  .install-page pre {
    overflow-x: auto;
    padding: 1rem;
    border-radius: 0.75rem;
    background: #101820;
    color: #f7fafc;
  }

  .install-page details {
    margin-top: 1rem;
  }

  .primary-link {
    display: inline-flex;
    min-height: 2.75rem;
    align-items: center;
    padding: 0.65rem 1rem;
    border-radius: 0.75rem;
    background: var(--accent-color);
    color: #fff;
    font-weight: 700;
    text-decoration: none;
  }

  .primary-link:focus-visible {
    outline: 3px solid var(--focus-color);
    outline-offset: 3px;
  }
</style>