# Security

## Reporting a vulnerability

Please report security issues **privately** through GitHub: open the repository's
**Security** tab and choose **Report a vulnerability**. Please don't open a public issue
for anything security-related. You'll get an acknowledgement as soon as possible, and a
fix will be prepared before any details are made public.

## Security model

Lyra is a local desktop app. It has no server, no accounts and no telemetry.

**Process layout.** `Lyra.app` launches two helper apps (`LyraAgentA`, `LyraAgentB`),
each hosting a WebKit YouTube Music player for one deck. Lyra captures only those
helpers' audio through Core Audio process taps.

**App ↔ helper IPC.** This channel carries YouTube session cookies, so:
- sockets live in `$TMPDIR/lyra-ipc` (the per-user private temp folder, mode `0700`), never in `/tmp`
- socket files are `0600`
- the app accepts a connection only from the same user (`getpeereid`) **and** from the PID of the helper it just launched (`LOCAL_PEERPID`); helpers only connect to a server owned by the same user
- only `youtube.com` / `google.com` cookies are shared with helpers

**Helpers.**
- They navigate only to `https` YouTube / Google sign-in hosts. Other main-frame navigations are cancelled.
- Video IDs are validated (`[A-Za-z0-9_-]{11}`) before use.
- Helpers exit as soon as the Lyra process ends, including a crash or force-quit. Lyra also stops any orphaned helpers at launch.

**Web content bridge.** The library's JavaScript bridge only accepts messages from the
main frame of `https://music.youtube.com`.

**Casting.**
- The live mix is served over plain HTTP on the local network, because Cast receivers require it.
- The stream path holds a random 128-bit token per session, and every other request gets `404`.
- Cast V2 control uses TLS. Cast devices present self-signed certificates, so they can't be validated against a public CA.

**Build.**
- Hardened runtime. The only entitlement is `com.apple.security.device.audio-input`.
- App Transport Security is on; only local networking is allowed over plain HTTP.
- Artwork is fetched over `https` only.
- Debug-only test hooks are compiled out of release builds.
- Public releases are ad-hoc signed, so no personal signing identity is embedded. They aren't notarized, which is why macOS asks for confirmation on first launch.

## Supported versions

Security fixes go into the latest release.
