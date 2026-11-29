Lyra for Windows  {VERSION}
============================

Lyra is a two-deck DJ app. It plays your own music files, and YouTube Music,
and it can mix them for you with its AI DJ.


Start it
--------
1. Unzip the whole "Lyra" folder anywhere you like (Desktop, Documents, a USB
   stick). Do not run Lyra from inside the zip file: unzip it first.
2. Open the folder and double-click  Lyra.exe.
   To get it on the Start menu or taskbar: right-click Lyra.exe, choose
   "Show more options" (Windows 11), then "Pin to Start" or "Pin to taskbar".
   To get a Desktop icon: right-click Lyra.exe, "Send to", "Desktop (create
   shortcut)".
3. The first time, choose how you want to play: "Let Lyra DJ" (simple) or
   "I'll DJ" (the full console). You can switch any time.

No installer, no administrator password, nothing is changed on your PC outside
the folders listed below.


"Windows protected your PC" (SmartScreen)
-----------------------------------------
This build is not signed with a paid certificate yet, so Windows shows a blue
"Windows protected your PC" window the first time you run it.

   Click "More info", then "Run anyway".

Windows asks only once for that copy of Lyra.exe. If your browser or Windows
also blocks the zip file itself, right-click the zip, choose Properties, tick
"Unblock", press OK, then unzip it again.


Getting music in
----------------
- Your own songs: press "Add Music" in the crate at the bottom, or drag audio
  files or a whole folder onto the Lyra window (MP3, WAV, FLAC, M4A, AIFF, AAC).
  Drop a file on a deck to load it straight away.
- YouTube Music: press "Sign in to YouTube Music" (in the crate, or in
  Settings > General). A window with Google's own sign-in page opens. Sign in
  once; Lyra uses the login on both decks. Lyra never sees your password, it only
  keeps the login cookies on this PC. Searching YouTube Music works without
  signing in; signing in brings your account (no ads with Premium).
- For a guided tour with sample songs, accept the tour offered on first launch,
  or open the "..." menu at the top right and choose "Learn Lyra...".


What Lyra needs
---------------
- Windows 10 version 2004 or newer, or Windows 11 (64-bit).
- A sound output: speakers or headphones. If there is none, Lyra says so and
  waits; press "Try again" once one is plugged in.
- The Microsoft Edge WebView2 Runtime, for YouTube Music and the other streaming
  decks. It is already part of Windows 11 and of up-to-date Windows 10. If Lyra
  says it is missing, press "Download from Microsoft" (or open
  https://developer.microsoft.com/microsoft-edge/webview2/ , choose the
  Evergreen Standalone or Bootstrapper installer), install it, and start Lyra
  again. Your own music files work without it.


Where your things are stored
----------------------------
- %LOCALAPPDATA%\Lyra   settings, library, crates, queue, AI DJ history, and the
                        YouTube Music logins (WebView2\DeckA and WebView2\DeckB)
- %APPDATA%\Lyra        MIDI controller mappings
- Windows Credential Manager, entries starting with "Lyra/": the AI keys you
  typed into Settings (they never go into a file)
To open a folder: press Windows+R, type  %LOCALAPPDATA%\Lyra  and press Enter.

Lyra checks once a day whether a newer version exists (Settings > General turns
it off). It sends no personal data and downloads nothing by itself.


Uninstall
---------
1. Close Lyra.
2. Delete the Lyra folder you unzipped.
3. To remove your data as well, delete  %LOCALAPPDATA%\Lyra  and
   %APPDATA%\Lyra . To remove saved AI keys, open Credential Manager in the
   Windows Control Panel and remove the entries that start with "Lyra/".


Trouble
-------
- Nothing happens when I start Lyra a second time: that is normal, it brings the
  open Lyra window to the front. One Lyra runs at a time.
- No sound: check the output in Settings > Audio, and that Windows is playing to
  the device you expect (Windows Settings > System > Sound).
- YouTube Music asks me to sign in again: press "Sign in to YouTube Music" once
  more. If Google shows a security check, finish it in the same window.

Lyra is free software (GPL-3.0). See LICENSE. The sample songs in the Samples
folder are CC0, see Samples\CREDITS.md.
