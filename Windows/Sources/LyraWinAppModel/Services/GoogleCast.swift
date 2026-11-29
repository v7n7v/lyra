// Google Cast lives in the LyraWinCast module (the Windows port of Sources/LyraDSP/GoogleCastManager.swift:
// DnsServiceBrowse discovery, Cast V2 over Schannel, a WinSock WAV stream server). It is re-exported here so
// `import LyraWinAppModel` keeps providing CastDevice, CastConnectionState and GoogleCastManager.
@_exported import LyraWinCast
