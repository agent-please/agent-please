# macOS release signing

`ATMZ-Developer-ID.p12.sops` is the SOPS-encrypted Developer ID Application
identity for `ATMZ AI INFORMATION TECHNOLOGY LTD` (`78Q48Y9XW2`). It contains
the certificate and private key used by the direct-release task and GitHub
Actions. Never commit the plaintext `.p12` or its export password.

The p12 export password is the native age value
`AGENT_PLEASE_MACOS_DEVELOPER_ID_P12_PASSWORD` in the cluster repository's root
`mise.toml`. Set it with hidden input:

```sh
mise set --age-encrypt --prompt \
  --age-ssh-recipient "$(ssh-keygen -y -f .saikat-machine-access-ed25519)" \
  AGENT_PLEASE_MACOS_DEVELOPER_ID_P12_PASSWORD
```

Restore the encrypted p12 to `~/.config/agent-please/`:

```sh
mise run agent-please-macos-signing-restore
```

Import it into the login keychain before a local release, then verify the
identity is `Developer ID Application: ATMZ AI INFORMATION TECHNOLOGY LTD
(78Q48Y9XW2)`:

```sh
security import ~/.config/agent-please/ATMZ-Developer-ID.p12 \
  -k ~/Library/Keychains/login.keychain-db \
  -T /usr/bin/codesign -T /usr/bin/security
security find-identity -v -p codesigning
```

CI receives `APPSTORE_CERTIFICATES_FILE_BASE64` and
`APPSTORE_CERTIFICATES_PASSWORD` as GitHub Actions secrets. Rotate the
certificate and both copies if the identity is ever exposed.
