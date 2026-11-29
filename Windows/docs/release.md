# Releasing Lyra for Windows

Phase P5 of `docs/plans/windows-port-plan.md`. Everything here lives under `Windows/`; the Mac release is
`Scripts/package_release.sh` and is not touched.

## What a release produces

| File (in `Windows/.dist/`) | What |
| --- | --- |
| `Lyra-<version>-windows-x64.zip` + `.sha256` | Portable build: unzip anywhere, run `Lyra\Lyra.exe` (the build product `LyraWin.exe` is renamed when staged; `Lyra\README.txt` explains the rest). Same naming as `Lyra-<version>-macOS.zip`; the checksum file is in `shasum -a 256` format. |
| `Lyra-<version>-windows-x64.msix` | Installable package (Start menu entry, clean uninstall, OS-managed updates through an App Installer file). Must be signed to install. |
| `Lyra/` | The staged folder both packages are made from. |

The version is not duplicated: the scripts read it from the `LYRA_VERSION` default in the Mac `Scripts/bundle_app.sh`
(currently 1.1.0), so a Mac version bump moves the Windows version too. Pass `-Version x.y.z` to any script to override.

## Requirements

Build machine:

- Swift for Windows (swift.org installer, 6.4.x) with its `SDKROOT` user variable.
- Visual Studio 2022 Build Tools: C++ x64 tools and the Windows 11 SDK (22621 or newer). `rc.exe`, `dumpbin.exe`,
  `makeappx.exe` and `signtool.exe` come from these. The scripts load `vcvars64.bat` themselves when `rc.exe` is not on PATH.
- The WebView2 SDK in `Windows/.deps` (git-ignored; `Scripts/fetch-webview2.ps1` restores it). WebView2Loader is linked
  statically into the helpers.
- The repository's `Assets/Narration` and `Assets/Samples` (they are copied into the package).

End users:

- **Windows 10 version 2004 (build 19041) or newer, x64.** Per-process loopback capture (the streaming decks' audio tap)
  needs it. The MSIX manifest enforces `MinVersion="10.0.19041.0"`.
- **WebView2 runtime** (the streaming decks). It ships with Windows 11 and with current Windows 10 via Windows Update /
  Microsoft Edge; otherwise it is the Evergreen install (<https://developer.microsoft.com/microsoft-edge/webview2/>).
  Lyra checks for it (`GetAvailableCoreWebView2BrowserVersionString`) before starting the helpers; when it is missing it
  shows "Install the Microsoft Edge WebView2 Runtime" on the decks and does not respawn them. The release notes should link
  the Evergreen installer.
- **No console window.** `LyraWin.exe` (shipped as `Lyra.exe`), `LyraAgentA.exe`, `LyraAgentB.exe` (and `LyraWinAgent.exe`) are linked with
  `/SUBSYSTEM:WINDOWS /ENTRY:mainCRTStartup`. Started from a shell without redirected output they reattach to the shell's
  console (so `LyraWin.exe --seconds 10` still prints its numbers there); started from Explorer they print nothing.
- **VC++ runtime: decision is app-local deployment.** `build-release.ps1` copies `vcruntime140.dll`,
  `vcruntime140_1.dll` and `msvcp140.dll` and **fails if any of the three is not staged** (from Visual Studio's `VC\Redist\MSVC\<ver>\x64\Microsoft.VC143.CRT`, falling back to
  the Swift runtime folder, which carries the same files) next to the executables. Microsoft permits redistributing these
  files with an app, and it means a clean Windows install needs no "Visual C++ Redistributable" first. The Universal CRT
  (`api-ms-win-crt-*`) is part of Windows 10+.
- The Swift runtime (`swiftCore.dll`, `Foundation.dll`, `_FoundationICU.dll`, ...) is also app-local: the script walks the import
  tables of the three executables with `dumpbin /dependents` and copies every DLL that exists in the Swift runtime folder
  (`%LOCALAPPDATA%\Programs\Swift\Runtimes\<ver>\usr\bin`). Windows' own DLLs are left alone. DLLs loaded at runtime with
  `LoadLibrary` are invisible to this walk; the clean-PATH check below is what catches them.

## 1. Build and stage

```powershell
Windows\Scripts\build-release.ps1            # version from the Mac bundle_app.sh; -Version 1.2.0 to override
```

Steps, in order:

1. `build-resources.ps1`: compiles `Packaging/Lyra.rc` with `rc.exe` into `Packaging/Lyra.res` (icon, application manifest,
   version info for the release version).
2. `swift build -c release --build-system native --package-path Windows --product LyraWin|LyraAgentA|LyraAgentB`.
3. Stages `Windows/.dist/Lyra/`: the three executables, the Swift + MSVC runtime DLLs, `Narration\{female,male}`,
   `Samples\` (Learn Lyra CC0 songs + `CREDITS.md`), `LICENSE`. The app finds narration and samples in its own folder
   (`<exe folder>\Narration`, `<exe folder>\Samples`), and the helpers as `LyraAgentA.exe` / `LyraAgentB.exe` next to
   `Lyra.exe`, so the flat layout is exactly what the code expects. The build product is `LyraWin.exe` (the SwiftPM target, which tests and
   `swift run` use); the staging step renames it to `Lyra.exe` because that is the name people see in Task Manager and in the unzipped folder.
   Nothing in the code depends on the file name: the single-instance check looks for the window class and title, the update check reads
   the version resource of whatever executable is running, the helpers are found as `LyraAgentA/B.exe` in the app's own folder.
   `Packaging/README.txt` is staged as `README.txt` (version filled in, CRLF): unzip, run `Lyra.exe`, the SmartScreen "More info >
   Run anyway" step, the WebView2 runtime, where data lives and how to uninstall (delete the folder, `%LOCALAPPDATA%\Lyra`,
   `%APPDATA%\Lyra` and the `Lyra/` Credential Manager entries). There is no installer and no script to run: Start menu and taskbar
   pinning are explained in the README (right-click `Lyra.exe`).
4. `verify-staged.ps1`, the **clean-PATH check**: starts `Lyra.exe --seconds 5` and `LyraAgentA.exe --deck A --parent-pid <short-lived
   process>` from a process whose PATH is only `System32` and `Windows` (no Swift, no Visual Studio, no SDK variables). The
   app must still be running after 5 seconds and exit 0 when its window is closed (it exits by itself if it implements
   `--seconds`; it does not yet); the helper must exit 0 when its parent ends. A missing DLL shows up as exit code
   `0xC0000135`. Skip with `-SkipVerify`.
5. `package-zip.ps1`: the portable zip and its checksum.

Useful switches: `-SkipBuild` (reuse the last release binaries), `-SwiftRuntime <folder>`.

### Embedded manifest, icon and version info

`Windows/Package.swift` links `Packaging/Lyra.res` into `LyraWin.exe`, `LyraAgentA.exe` and `LyraAgentB.exe` through
`linkerSettings: [.unsafeFlags([".../Packaging/Lyra.res"])]` (a compiled resource file is an ordinary linker input; the manifest
is a root package, so `unsafeFlags` is allowed). The `.res` is committed and deterministic, so a plain `swift build` or
`swift test` works without running any script; `build-release.ps1` regenerates it so the version info matches the release.
`mt.exe` post-processing was not chosen because the icon needs `rc.exe` anyway and a link-time resource survives a rebuild
without an extra step.

`Packaging/Lyra.manifest` declares: PerMonitorV2 DPI awareness (`dpiAwareness` plus the legacy `dpiAware` for older builds),
`longPathAware`, `activeCodePage` UTF-8, `supportedOS` GUIDs for Windows 7 through 11 (so the shell applies no compatibility
shims), Common Controls v6 (the native EDIT control used for text fields is themed), and `asInvoker`.

### Icon

`Scripts/make-icons.ps1` (System.Drawing only) converts `Assets/AppIconSource.png`, the 1024 px master the Mac build also
uses, into `Packaging/Lyra.ico` (16, 24, 32, 48, 64, 128, 256 px, PNG-compressed entries) and the MSIX tile images in
`Packaging/Assets/`. The outputs are committed; rerun the script only when the master changes (then rerun
`build-resources.ps1`).

## 2. MSIX

```powershell
Windows\Scripts\package-msix.ps1 -IdentityName "<Owner.Lyra>" -Publisher "CN=<exact certificate subject>" -PublisherDisplayName "<Name>"
```

`Packaging/AppxManifest.xml` is a template: the identity name, publisher and display name are **placeholders** until the
owner supplies them (defaults `Lyra.Placeholder` / `CN=Lyra Placeholder`; the script warns). It declares the capabilities
`internetClient`, `privateNetworkClientServer` (Cast discovery and the local stream server) and `runFullTrust`; the app and the
two helpers as `Windows.FullTrustApplication` entries (the helpers have no Start menu entry); the minimum OS 10.0.19041.
`makeappx.exe pack` builds `Lyra-<version>-windows-x64.msix` from `Windows/.dist/msix-layout/`.

Notes for the packaged app: files under `%APPDATA%` and `%LOCALAPPDATA%` are redirected by MSIX to a per-package store
(transparent to the app; they are removed on uninstall). The install folder is read-only, which is fine because the app only
reads `Narration\` and `Samples\` there. Check on a test install that process-loopback capture, MIDI and Cast work from the
package (no extra capability is expected for them; if audio capture is refused, add the `microphone` capability and retest).

## 3. Signing (needs the owner)

`Scripts/sign.ps1` signs with `signtool` (SHA-256 digest, RFC 3161 timestamp). It never creates, imports or trusts a
certificate. Certificate options, in the order of recommendation:

- **Azure Trusted Signing** or an OV/EV code-signing certificate from a CA (SmartScreen reputation: EV is immediate, the
  others build up with downloads). A certificate on a hardware token or cloud HSM is used with `-Thumbprint`.
- A `.pfx` file: `-PfxPath <file> ` and the password in `$env:LYRA_PFX_PASSWORD` (or `-PfxPassword`).

```powershell
Windows\Scripts\sign.ps1 -Target Exes -PfxPath C:\path\owner.pfx           # LyraWin/LyraAgentA/LyraAgentB in .dist\Lyra
Windows\Scripts\package-zip.ps1                                             # re-zip with the signed exes
Windows\Scripts\package-msix.ps1 -IdentityName ... -Publisher "<cert subject>"   # re-package with the signed exes
Windows\Scripts\sign.ps1 -Target Msix -PfxPath C:\path\owner.pfx
```

The MSIX `Publisher` must equal the certificate subject; `sign.ps1` checks that and stops with a clear message. The
`-TimestampUrl` default is DigiCert's (`http://timestamp.digicert.com`); use the CA's own if it has one.

### Test-installing without a purchased certificate (the owner's choice; do it on a test machine)

Not scripted and not done by the build, because it changes the trust of the machine:

1. Create a self-signed certificate whose subject equals the manifest publisher
   (`New-SelfSignedCertificate -Type Custom -Subject "CN=Lyra Test" -KeyUsage DigitalSignature -FriendlyName "Lyra test"
   -CertStoreLocation Cert:\CurrentUser\My -TextExtension @("2.5.29.37={text}1.3.6.1.5.5.7.3.3", "2.5.29.19={text}")`).
2. Build with `package-msix.ps1 -IdentityName Lyra.Test -Publisher "CN=Lyra Test"` and sign with `sign.ps1 -Thumbprint <thumbprint>`.
3. Export the public certificate and import it into **Local Machine > Trusted People** (administrator), then
   `Add-AppxPackage .\Lyra-<version>-windows-x64.msix`. Remove it later with `Get-AppxPackage *Lyra.Test* | Remove-AppxPackage`
   and delete the certificate from Trusted People.
4. Without any certificate, Developer Mode allows registering the unpacked layout:
   `Add-AppxPackage -Register Windows\.dist\msix-layout\AppxManifest.xml`.

## 4. Release on GitHub

Attach to the release (alongside the Mac zip; releases are tagged `v<version>` like the Mac ones):
`Lyra-<version>-windows-x64.zip`, its `.sha256`, `Lyra-<version>-windows-x64.msix`, and `Lyra.appinstaller` (below).
Mention in the notes: Windows 10 2004+ x64, the WebView2 runtime, and SmartScreen ("More info > Run anyway") until the
signing certificate has reputation.

## 5. Auto-update plan (recommendation)

**Recommended: MSIX + App Installer file on GitHub Releases, with the portable zip as the manual fallback.**

- Publish `Lyra.appinstaller` next to the MSIX in each release and point the install link at
  `https://github.com/v7n7v/lyra/releases/latest/download/Lyra.appinstaller`. Windows then installs from it, checks for a
  newer version at launch (every 12 hours or so) and updates in the background, with delta downloads and rollback, no
  update code in the app and no elevation:

  ```xml
  <AppInstaller xmlns="http://schemas.microsoft.com/appx/appinstaller/2018"
                Version="1.1.0.0" Uri="https://github.com/v7n7v/lyra/releases/latest/download/Lyra.appinstaller">
    <MainPackage Name="<identity name>" Publisher="<cert subject>" Version="1.1.0.0" ProcessorArchitecture="x64"
                 Uri="https://github.com/v7n7v/lyra/releases/latest/download/Lyra-1.1.0-windows-x64.msix"/>
    <UpdateSettings><OnLaunch HoursBetweenUpdateChecks="12" ShowPrompt="false" UpdateBlocksActivation="false"/></UpdateSettings>
  </AppInstaller>
  ```
  The CI job generates it with the release version; verify once that App Installer follows the `releases/latest/download`
  redirect for both URIs (it does for GitHub-hosted files today; if it ever stops, host the two files on a static URL).
  The MSIX must be signed with a certificate the machine trusts (a CA-issued one), and `Version` must increase each release.
- **Portable zip users** get a small in-app "new version" notice (implemented: `Sources/LyraWinAppModel/Services/UpdateCheck.swift`):
  - What it does: when the app starts (not in `--isolated`, `--screenshot` or `--seconds` self-check runs), and at most once
    every 24 hours (the time of the last attempt is stored with the other preferences; a failed or offline attempt counts, so it is
    retried the next day, never in a loop), it sends one `GET https://api.github.com/repos/v7n7v/lyra/releases/latest` with the
    fixed `User-Agent: Lyra-Windows-Updater` (and `Accept: application/vnd.github+json`). No cookies, token, identifiers or other
    user data; an ephemeral URLSession with a 15 s timeout. Nothing is downloaded or installed.
  - What it compares: `tag_name` (`v1.1.0`) against the product version the release build embeds in `LyraWin.exe`
    (`Packaging/Lyra.rc` compiled into `Lyra.res`; the app reads its own `VS_VERSIONINFO` resource, so the Mac version in
    `bundle_app.sh` stays the single source; `LyraWin.exe --version` prints it). Versions compare numerically (1.10.0 > 1.9.9);
    drafts, pre-releases and tags that are not plain version numbers are ignored. Because Mac and Windows share one
    repository and one version, the notice only fires when the release has a `windows-x64` asset.
  - What the user sees: a quiet note in the header between the A ▸ B strip and the master block, "Lyra 1.2.0 is available —
    download it from GitHub Releases" (shortened to "Lyra 1.2.0 is available" / "Update 1.2.0" on narrower windows). Clicking it opens
    the release page with `ShellExecuteW`; only `https://github.com/v7n7v/lyra/releases...` addresses are ever opened, whatever the
    response says. The result is remembered, so the note stays across launches until the app is updated.
  - Switch: Settings > General > "Check for updates" (on by default), stored in the app preferences (`lyra.windows.updateCheck.enabled`).
    Off means no request and no note.
  - MSIX: when `GetCurrentPackageFullName` says the process is packaged, the check does nothing (no request, no note, no switch):
    Windows updates the package through the App Installer file.
  - No self-replacing code (an exe that overwrites itself is where signing, permissions and antivirus problems start).
- Rejected alternatives: Squirrel/Velopack (a second installer technology to maintain), a custom downloader (signature
  verification and rollback to be written by us).

## 6. GitHub Actions job (Windows)

Run on `windows-latest` (Visual Studio 2022, the Windows SDK, PowerShell 7 and the signtool are preinstalled), on tag pushes
`v*` and manual dispatch:

```yaml
windows-release:
  runs-on: windows-latest
  steps:
    - uses: actions/checkout@v4
    - uses: compnerd/gha-setup-swift@main          # or swift-actions/setup-swift; pin Swift 6.4.x
      with: { swift-version: swift-6.4.3-release, swift-build: 6.4.3-RELEASE }
    - name: WebView2 SDK
      run: Windows\Scripts\fetch-webview2.ps1
    - name: Build and test (all slices; no audio device or desktop on hosted runners)
      run: Windows\Scripts\ci.ps1 -NoDevice
    - name: Build, stage, verify, zip
      run: Windows\Scripts\build-release.ps1      # runs the clean-PATH check on the runner
    - name: Sign and package MSIX               # only when the secrets exist
      if: ${{ env.HAS_SIGNING == 'true' }}
      env: { LYRA_PFX_PASSWORD: '${{ secrets.WINDOWS_PFX_PASSWORD }}' }
      run: |
        [IO.File]::WriteAllBytes("$env:RUNNER_TEMP\lyra.pfx", [Convert]::FromBase64String("${{ secrets.WINDOWS_PFX_BASE64 }}"))
        Windows\Scripts\sign.ps1 -Target Exes -PfxPath "$env:RUNNER_TEMP\lyra.pfx"
        Windows\Scripts\package-zip.ps1
        Windows\Scripts\package-msix.ps1 -IdentityName "${{ vars.MSIX_IDENTITY }}" -Publisher "${{ vars.MSIX_PUBLISHER }}" -PublisherDisplayName "${{ vars.MSIX_PUBLISHER_NAME }}"
        Windows\Scripts\sign.ps1 -Target Msix -PfxPath "$env:RUNNER_TEMP\lyra.pfx"
    - uses: actions/upload-artifact@v4
      with:
        name: lyra-windows
        path: |
          Windows/.dist/Lyra-*-windows-x64.zip
          Windows/.dist/Lyra-*-windows-x64.zip.sha256
          Windows/.dist/Lyra-*-windows-x64.msix
    - name: Attach to the release (tag builds)
      if: startsWith(github.ref, 'refs/tags/v')
      run: gh release upload "${{ github.ref_name }}" (Get-ChildItem Windows\.dist\Lyra-*-windows-x64.*).FullName --clobber
      env: { GH_TOKEN: '${{ secrets.GITHUB_TOKEN }}' }
```

Without signing secrets the job still produces the (unsigned) zip, which is what the first public Windows builds can ship; add the
MSIX and `Lyra.appinstaller` once the certificate and the publisher identity exist. Hosted runners have no audio device, so the
audio tests that need real hardware must stay out of that job (the clean-PATH check only opens the app window).

## 7. CI script: `Scripts/ci.ps1`

One command for "does everything build and pass": the build for the root package and for `Windows/`, then every test, in slices, with a summary table.

```powershell
Windows\Scripts\ci.ps1                 # full run (a machine with an audio device and a desktop)
Windows\Scripts\ci.ps1 -NoDevice       # hosted runner: leaves out the slices that need a desktop or WebView2
Windows\Scripts\ci.ps1 -Quick          # fast pre-push check: also leaves out the slow DSP [D-L] slice
Windows\Scripts\ci.ps1 -Skip Agent,Cast
```

What it does:

1. **Environment.** Works from a plain PowerShell window: finds Visual Studio with `vswhere` (falling back to the default install folders) and imports `vcvars64.bat`; takes `SDKROOT`
   from `$env:SDKROOT` if the CI job set it, else from the user or machine environment; adds the machine and user `PATH` entries for `swift.exe` if the shell started without them. It fetches
   the WebView2 SDK when `Windows\.deps\webview2` is missing.
2. **Build.** `swift build --build-system native --build-tests` for the root package, then the same with `--package-path Windows`. A build failure is reported and the slices of that package are marked "NOT RUN".
3. **Tests, in slices.** A `--filter` on a whole large test target fails on Windows with error 206 ("file name is invalid": the list of test names is too long for one command line), so the two big
   targets run as letter slices and every other target as its own filter. Each slice is `swift test --skip-build --build-system native --filter <regex>` (plus `--package-path Windows` for the Windows package):

   | Slice id | Package | Filter | Notes |
   |---|---|---|---|
   | `Core.A-L`, `Core.M-Z` | root | `LyraCoreTests\.[A-L]`, `LyraCoreTests\.[M-Z]` | |
   | `DSP.A`, `DSP.B-C`, `DSP.D-L`, `DSP.M-R`, `DSP.S-Z` | root | `LyraDSPTests\.A` ... `\.[S-Z]` | `DSP.D-L` is the slow one (about 130 s) |
   | `WinDSP`, `WinAudio` | root | `LyraWinDSPTests`, `LyraWinAudioTests` | WinAudio about 60 s; tests that need a render endpoint skip themselves without one |
   | `UI`, `Console` | `Windows/` | `LyraWinUITests`, `LyraWinConsoleTests` | open native windows: need a desktop session |
   | `AppModel`, `MIDI`, `Cast` | `Windows/` | `LyraWinAppModelTests`, `LyraWinMIDITests`, `LyraWinCastTests` | |
   | `Agent` | `Windows/` | `LyraWinAgentTests` | about 70 s; spawns LyraAgentA.exe (WebView2 runtime, loopback capture) |

   (After the `Core/` split the root-package slices come from `--package-path Core`: `Windows/docs/split-migration.md` step 8.)
4. **Summary.** For every slice the last `Executed N tests, with [S tests skipped and ] F failures` line is parsed. Skipped tests (`XCTSkip`) count as executed. The script prints a table
   (executed, skipped, failures, seconds, result) and exits 1 on any build failure, any slice with `F > 0` or a non-zero exit code, and any slice that executed 0 tests (a filter that
   matches nothing is a failure, not a pass). Full logs per step are in `Windows\.ci\` (git-ignored); with `GITHUB_STEP_SUMMARY` set the table is also written there.

Parameters: `-Skip` takes slice ids, target names or filter text. `-Quick` and `-NoDevice` are described below. `-SkipBuild` reuses an existing build.

### Time budget

The aim is under 10 minutes on a runner. Measured on 2026-11-29 on a development machine (full run, `windows/split-prep`, from a plain PowerShell): 2379 tests in 15 slices, 0 failures,
**605 s (10.1 min) in total**: the two builds took 66 s (root) and 64 s (`Windows/`) and the tests about 470 s. The slow slices are DSP `[D-L]` 127 s, Agent 70 s and WinAudio 61 s; WinDSP 25 s,
AppModel 43 s, DSP `[S-Z]` 33 s, Console 24 s, Core `[A-L]` 19 s and DSP `[B-C]` 25 s; every other slice is under 20 s. That is just over the budget, so on a slower hosted runner expect more:
cache `.build` between runs (`actions/cache`, keyed on the Swift version and the manifests), use `-NoDevice` there (drops Agent, UI and Console: about 100 s), and use `-Quick` for pull requests (also drops
DSP `[D-L]`, about 230 s saved in all) while the nightly or tag job runs the full set.

### Tests that need an audio device or a desktop (`-NoDevice`)

GitHub's hosted Windows runners have no audio output device (the audio service may not even run) and no interactive desktop. The tests handle that in two ways:

- **Self-skipping per test.** The audio tests call `XCTSkip` when `lyra_device_count()` is 0 ("no render endpoint"), when the MF encoder or the tone helper is missing, when there is no MIDI input,
  and the UI tests skip when no window can be created ("no desktop available to create a window"). Nothing reads an environment variable for this. So on a runner without a device these tests
  usually report as skipped, but a hang or a crash in a device call cannot be ruled out in advance.
- **`-NoDevice`** removes the slices that depend on a desktop session or on the WebView2 runtime plus an endpoint: `UI`, `Console` (native windows, D3D) and `Agent` (spawns the deck helper,
  loopback capture). The remaining slices (`WinAudio`, `WinDSP`, `AppModel`, `MIDI`, `Cast`) stay in, because their device tests skip themselves. Use `-NoDevice` on hosted runners; run the full script
  (or a self-hosted runner with a sound card and a logged-in desktop) before releases. A slice that is skipped is printed in the table as `skipped (-NoDevice)`, so a green run says what it did not run.

## Owner checklist before the first public Windows release

1. Decide the signing route (Azure Trusted Signing, an OV/EV certificate, or none for a zip-only first release) and supply the
   certificate (PFX or token thumbprint); decide the publisher identity (`Publisher` = certificate subject) and the permanent
   MSIX identity name.
2. Add the signing secrets / variables to the repository for the CI job.
3. Test-install the signed MSIX on a clean Windows 10 and a Windows 11 machine, and run the clean-PATH check there too.
4. Confirm the App Installer redirect behaviour on the first release, then keep `Lyra.appinstaller` in every release.

## First launch on a clean PC

What a new user meets, in order (all of it is covered by `FirstRunTests`, `SessionSyncProcessTests` and screenshots of a fresh
`LYRA_DATA_DIR`):

1. **The window** opens centred on the primary monitor's work area (taskbar excluded) at 1440 x 900 dp, but never larger than that work
   area, whatever the DPI (`lw_window_create`).
2. **"How do you want to play?"** (Lite or Advanced), then the one-time tour offer. A brand-new install (no songs, nothing queued or
   played) also opens the crate, so the empty state is on screen: "No songs yet", with **Add Music** (files or a folder), **Sign in to
   YouTube Music**, and "drop them here". Dropping files or a folder on the window adds them to the library; dropping on a deck loads it.
3. **No sound output.** If the audio engine cannot open an output, a card says "Lyra can't find a sound output" with **Try again**,
   **Sound settings** (`ms-settings:sound`) and **Not now**, instead of a message that disappears from the header strip. Test seam:
   `LYRA_SIMULATE_NO_AUDIO_DEVICE=1`.
4. **No WebView2 runtime.** The existing deck message stays, and a card says "Streaming needs the WebView2 runtime" with **Download from
   Microsoft** (opens `https://developer.microsoft.com/microsoft-edge/webview2/` in the browser). Own files keep working. Test seam:
   `LYRA_SIMULATE_NO_WEBVIEW2=1`.
5. **YouTube Music sign-in.** **Sign in to YouTube Music** (empty library, the YouTube Music source in the crate, Settings > General)
   sends `signIn(.youtubeMusic)` to deck A's helper (deck B's when only that one runs): its window (900 x 760, on top) opens on
   Google's own page and closes itself when the page reaches music.youtube.com.

### One sign-in for both decks

The two helpers cannot share one WebView2 user-data folder (one browser process per folder), so the session is copied instead. The
Mac does it with a Library web view and `syncSession`; Windows has no Library web view, so the helper that was signed in on exports its
cookies (`ICoreWebView2CookieManager::GetCookies`, new `lyra_wv_get_cookies`) and the app copies them into the other helper with the
existing `syncSession` (`AddOrUpdateCookie`, persistent cookies survive a restart in that profile):

- The wire is the shared `AgentCommand` / `AgentEvent` enums, which `Windows/` may not extend. `LyraWinSessionExport` defines two
  reserved forms that the Mac ignores: an **empty** `syncSession(service, [], [:])` means "send me your session", and the reply is an
  `error` event whose text starts with `lyra-session:` (service, reason, base64 JSON of the cookies). The app intercepts it before it
  could be shown as an error. After the Core split this should become two proper enum cases.
- Only cookies inside the service's session domains (`SessionSync.filterCookies`: youtube.com, google.com) are exported or accepted.
  Values are never logged (the trace line prints a count) and never written to disk by Lyra; the only copy besides each helper's own
  profile is the app's in-memory `sessionCache`.
- When the sign-in window closes itself, the helper exports 1.5 s later (reason `signin`) and the app copies to the other deck. When a
  helper starts and the app has nothing cached, it asks that helper what its profile holds (reason `state`): a login found there is
  cached, flips "signed in" in the UI, and is copied to a deck that reported none. A helper that connects later gets the cached
  session, as on the Mac.
- Tests: `SessionSyncProcessTests` runs two real `LyraAgentA.exe` helpers (deck A, deck B, scratch profiles): a local page on
  `lyra-test.youtube.com` (`LYRA_AGENT_TEST_PAGE_HOST`) sets a login cookie in A, A exports it, it is imported into B and B's own cookie
  store reports it, HttpOnly flag included. `FirstRunTests` covers the app side against the fake helper (sign in on one deck reaches both,
  cold start with a login in one profile, no helper running). No Google account is involved anywhere.

## Checking the staged build without touching real data

`LYRA_DATA_DIR=<folder>` moves the app's own files (settings, queue, cues, crates, MIDI bindings, narration choice and the
preferences suite) into that folder and keeps secrets in memory only; `LYRA_WEBVIEW2_USER_DATA=<folder>` does the same for the
two helpers' browser profiles. LyraCore's rebuildable caches (`%LOCALAPPDATA%\Lyra\Waveforms` and `LearnedWaveforms`) keep their fixed
location. Test flags of `LyraWin.exe` (`Lyra.exe` in the staged folder): `--choose lite|advanced` answers the first-launch question and `--source youtube` opens the YouTube Music source (both for screenshots of a fresh data folder); `--queue A.wav,B.wav --autopilot --exit-after-transition` (with `--isolated --audio`) proves that
Autopilot mixes by itself near the end of a track and prints the timeline; `--youtube-a <videoID> --seconds N` loads a YouTube Music
video on deck A and reports the helper, the player and the tap source (`inPage` expected); `--version` prints the embedded version.
