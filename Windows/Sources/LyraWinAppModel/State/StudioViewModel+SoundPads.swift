import Foundation
import LyraCore
import LyraDSPCore

// Mac: State/StudioViewModel+SoundPads.swift. Sound pads: each deck's four hot-cue pads can fire one-shot DJ sounds instead of cues.
// Deck A's pads fire slots 0-3 of the active bank, deck B's slots 4-7. The sampler lives in the engine
// (`SoundPadPlayer`, mixed into the master bus before master volume and the limiter); this file is the app side:
// the library, banks, settings, lazy loading and beat quantize.

/// Bookkeeping the sound pads keep between calls (main thread only).
final class SoundPadRuntime {
    let catalog: SoundCatalog
    init(catalog: SoundCatalog) { self.catalog = catalog }
    var itemsByID: [String: SoundItem] = [:]
    /// Loads in flight, so a pad hit and a preload of the same sound share one decode.
    var loading: [String: Task<Bool, Never>] = [:]
    /// Slots whose pad is down right now.
    var holds = SoundPadHolds()
    /// Newest hit per slot, so a late-finishing load only fires for the hit that asked for it.
    var fireSerial: [Int: Int] = [:]
    var serialCounter = 0
}

extension StudioViewModel {

    // MARK: Library

    /// Reads the bundled catalog and the imports again and republishes `soundCatalogItems`.
    func refreshSoundCatalog() {
        soundPads.catalog.reload()
        publishSoundCatalog()
    }

    private func publishSoundCatalog() {
        let items = soundPads.catalog.all
        soundPads.itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        soundCatalogItems = items
    }

    /// Launch: reads the library, sets the engine's sounds level and loads the active bank's eight sounds.
    func startSoundPads() {
        refreshSoundCatalog()
        engine.setSoundsVolume(settings.soundsVolume)
        preloadActiveSoundBank()
    }

    public func importSound(from url: URL) throws {
        _ = try soundPads.catalog.import(url: url)
        publishSoundCatalog()
    }

    /// Deletes an imported sound (bundled ones stay) and empties any bank slot that held it.
    public func removeImportedSound(_ id: String) {
        guard soundPads.catalog.item(id: id)?.isImported == true else { return }
        soundPads.catalog.remove(id: id)
        var edited = settings
        if edited.removeSoundFromBanks(id) { updateSettings { $0 = edited } }
        publishSoundCatalog()
    }

    // MARK: Banks

    public var soundBanks: [SoundPadBank] { settings.soundBanks }

    public var activeSoundBank: SoundPadBank {
        settings.soundBanks.first { $0.id == settings.activeSoundBankID }
            ?? settings.soundBanks.first
            ?? SoundPadBank.defaultBanks[0]
    }

    public func selectSoundBank(_ id: String) {
        guard settings.soundBanks.contains(where: { $0.id == id }), id != settings.activeSoundBankID else { return }
        updateSettings { $0.activeSoundBankID = id }
        preloadActiveSoundBank()
    }

    /// "New set…": a set called `name` (empty, or a copy of the active one), made the active set. False for an empty name.
    @discardableResult
    public func createSoundBank(named name: String, duplicatingActive: Bool) -> Bool {
        let source = duplicatingActive ? activeSoundBank.id : nil
        var edited = settings
        guard edited.addSoundBank(named: name, duplicating: source) != nil else { return false }
        updateSettings { $0 = edited }
        preloadActiveSoundBank()
        return true
    }

    /// "Rename…": the active set, built-in ones too. False for an empty name.
    @discardableResult
    public func renameActiveSoundBank(to name: String) -> Bool {
        let id = activeSoundBank.id
        var edited = settings
        guard edited.renameSoundBank(id, to: name) else { return false }
        updateSettings { $0 = edited }
        return true
    }

    /// "Delete set": the active set when the user made it (the built-in ones stay); the pads fall back to Party.
    @discardableResult
    public func deleteActiveSoundBank() -> Bool {
        let id = activeSoundBank.id
        var edited = settings
        guard edited.deleteSoundBank(id) else { return false }
        updateSettings { $0 = edited }
        preloadActiveSoundBank()
        return true
    }

    /// Puts a sound in one of the active bank's eight slots (0-7); "" empties the slot.
    public func assignSound(_ soundID: String, toSlot slot: Int) {
        guard (0..<SoundPadBank.slotCount).contains(slot) else { return }
        let activeID = activeSoundBank.id
        updateSettings { $0.assignSound(soundID, toSlot: slot, inBank: activeID) }
        if let item = soundPads.itemsByID[soundID] { Task { _ = await ensureSoundLoaded(item) } }
    }

    private func preloadActiveSoundBank() {
        for id in activeSoundBank.slots where !id.isEmpty {
            if let item = soundPads.itemsByID[id] { Task { _ = await ensureSoundLoaded(item) } }
        }
    }

    // MARK: Options

    /// The Sounds level. The engine follows at once; `persist` false (a slider mid-drag) skips the settings write and
    /// the republish, which the end of the drag does with `persist` true.
    public func setSoundsVolume(_ v: Float, persist: Bool = true) {
        let level = v.isFinite ? min(max(v, 0), 1) : settings.soundsVolume
        engine.setSoundsVolume(level)
        if persist { updateSettings { $0.soundsVolume = level } }
    }

    public func setSoundsQuantize(_ on: Bool) {
        updateSettings { $0.soundsQuantize = on }
    }

    // MARK: Pads

    public func padMode(_ deck: DeckID) -> PadMode {
        deck == .a ? settings.padModeA : settings.padModeB
    }

    public func setPadMode(_ deck: DeckID, _ mode: PadMode) {
        guard padMode(deck) != mode else { return }
        if mode == .cues {
            // Leaving Sounds: a held pad of this deck lets go.
            for slot in soundPads.holds.releaseAll(onDeck: deck) { engine.releaseSound(slot: slot) }
        }
        updateSettings { deck == .a ? ($0.padModeA = mode) : ($0.padModeB = mode) }
    }

    /// The sound on a deck's pad (index 0-3) in the active bank; nil when the slot is empty or the sound is gone.
    public func padSound(_ deck: DeckID, index: Int) -> SoundItem? {
        guard let slot = SoundPadMapping.slot(deck: deck, index: index) else { return nil }
        let slots = activeSoundBank.slots
        guard slot < slots.count, !slots[slot].isEmpty else { return nil }
        return soundPads.itemsByID[slots[slot]]
    }

    /// Pad down: fires the pad's sound (a holdable one loops until `releasePad`). A sound still loading fires as soon
    /// as it is ready.
    public func firePad(_ deck: DeckID, index: Int) {
        guard let slot = SoundPadMapping.slot(deck: deck, index: index), let item = padSound(deck, index: index) else { return }
        soundPads.holds.press(slot)
        soundPads.serialCounter += 1
        let serial = soundPads.serialCounter
        soundPads.fireSerial[slot] = serial
        if engine.isSoundLoaded(id: item.id) {
            fireSound(item, slot: slot, deck: deck)
            return
        }
        Task {
            guard await ensureSoundLoaded(item), soundPads.fireSerial[slot] == serial else { return }
            fireSound(item, slot: slot, deck: deck)
        }
    }

    /// Pad up: a looping sound leaves its loop and plays on to its end.
    public func releasePad(_ deck: DeckID, index: Int) {
        guard let slot = SoundPadMapping.slot(deck: deck, index: index) else { return }
        guard soundPads.holds.release(slot) else { return }
        engine.releaseSound(slot: slot)
    }

    /// Lets go of every pad that is down (the app lost the keyboard and the mouse: a release would never arrive).
    public func releaseAllPads() {
        for slot in soundPads.holds.releaseAll() { engine.releaseSound(slot: slot) }
    }

    /// For the pad LEDs: true while the pad's sound plays (cheap; read it on the UI's usual refresh).
    public func isPadPlaying(_ deck: DeckID, index: Int) -> Bool {
        guard let slot = SoundPadMapping.slot(deck: deck, index: index) else { return false }
        return engine.isSoundSlotPlaying(slot)
    }

    /// Auditions a sound on the headphones (or quietly on the master when no headphone output is set).
    public func previewSound(_ soundID: String) {
        guard let item = soundPads.itemsByID[soundID] else { return }
        Task {
            guard await ensureSoundLoaded(item) else { return }
            engine.previewSound(id: item.id)
        }
    }

    // MARK: Firing

    private func fireSound(_ item: SoundItem, slot: Int, deck: DeckID) {
        // A holdable sound loops only while its pad is still down (a tap that ended during a load plays once).
        let loop = item.holdable && soundPads.holds.isHeld(slot)
        engine.triggerSound(id: item.id, slot: slot, loopWhileHeld: loop,
                            startDelayFrames: soundQuantizeFrames(preferring: deck),
                            loopStart: item.loopStart, loopEnd: item.loopEnd)
    }

    /// With quantize on: frames to the next beat of a playing deck that has a usable beat grid (the pad's own deck
    /// first, then the other). 0 when quantize is off or neither deck has one: the sound fires at once.
    private func soundQuantizeFrames(preferring deck: DeckID) -> Int {
        guard settings.soundsQuantize,
              let choice = SoundQuantize.choice(preferring: deck, delay: { stuntBeatDelay($0) }) else { return 0 }
        return SoundQuantize.delayFrames(delaySeconds: choice.delaySeconds, sampleRate: sampleRate)
    }

    // MARK: Loading

    /// Decodes a sound into the engine once (concurrent callers share the load). False when the file is missing or
    /// can't be decoded.
    private func ensureSoundLoaded(_ item: SoundItem) async -> Bool {
        if engine.isSoundLoaded(id: item.id) { return true }
        if let running = soundPads.loading[item.id] { return await running.value }
        guard let url = soundPads.catalog.url(for: item) else { return false }
        let engine = self.engine
        let id = item.id
        let task = Task { () -> Bool in
            do { try await engine.loadSound(id: id, url: url); return true } catch { return false }
        }
        soundPads.loading[id] = task
        let ok = await task.value
        soundPads.loading[id] = nil
        return ok
    }
}
