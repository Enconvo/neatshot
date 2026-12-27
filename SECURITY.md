# Security Policy

## Reporting a Vulnerability

Please do not open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately through **GitHub Private Vulnerability Reporting**:

1. Open the repository's **Security** tab on GitHub.
2. Select **Advisories** and click **Report a vulnerability**.
3. Describe the issue, affected component, and steps to reproduce.

## What to Include

To help us investigate safely and quickly, please include:

- NeatShot version and macOS version (or commit SHA if built from source)
- Affected component (macOS app, `NeatShotKit`, MCP server / CLI, URL scheme automation, or `cloud/share` Worker)
- Clear reproduction steps or a minimal proof of concept
- Expected versus actual behavior and security impact

Please redact personal screenshots, recordings, API keys (such as Soniox keys), share tokens, and private file paths from any logs or attachments you send.

## Scope Notes

- **macOS permissions:** NeatShot requests Screen Recording, Accessibility (Device Control & Data Access on macOS 27), Microphone, Camera, and Input Monitoring only through macOS privacy controls.
- **Local automation (MCP / CLI / URL scheme):** Off by default. When enabled, the local Unix socket (`mcp.sock`) restricts access to the same macOS user account (`0600` permissions and peer UID verification).
- **Spoken labels:** On-device recognition keeps audio on the Mac. If you enter your own Soniox API key, it is stored in your macOS Keychain and voice audio streams directly from your Mac to Soniox.
- **Share links (`cloud/share`):** Opt-in when you choose Copy Link; links expire after 1 day or earlier when deleted with the share's control token.
