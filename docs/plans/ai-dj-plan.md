# AI DJ (M8): implementation plan

Status: plan, 2026-11-27. Not started. To be built like the earlier rounds: frozen contracts first, then a builder swarm in isolated worktrees, an Opus critic on every package (up to two fix rounds), then integration and live checks.

## 1. Goal

Press **AI DJ**, pick a genre and a vibe, and Lyra plays the most entertaining set it can: popular, well-loved songs in a deliberate order, mixed with transitions and effects that suit the genre. It works with **any AI provider key** the user brings.

There are two ways to run it, sharing one brain:

- **Hands-free:** the AI DJ chooses and mixes everything.
- **Co-pilot:** the AI DJ proposes the next songs and the transition with its reasons. The user approves, swaps or removes them, and whatever is approved plays.

## 2. Decisions from the owner

| Question | Decision |
|---|---|
| Genres | **Ethiopian first.** Then five popular English-language genres: **Pop, Hip-Hop/Rap, R&B, Dance/EDM, Rock**. Country is the first alternate if one of these disappoints. |
| Music source | **YouTube Music.** It is the only streaming service where two tracks can overlap, so real blends are possible. Local files work too. Apple Music and Spotify are left out of AI DJ sets for now. |
| Mode | **Both** hands-free and co-pilot. |
| Extra keys | An AI key is required. A YouTube Data API key and a Last.fm key are optional (both free) and make popularity data better. |
| Voice | No spoken DJ for now. It may come later. |

## 3. Principles

1. **The AI is the brain; Autopilot is the hands.**
   - The model picks songs, plans the set and chooses how each transition should feel.
   - The existing Autopilot does the beatmatching, timing, EQ and effects on the audio clock.
   - The model never acts in real time. It works 2–3 songs ahead.
2. **Real data beats model memory.**
   - The model may suggest songs. Every song must then be found on YouTube Music, and its popularity comes from real counts.
   - Numbers the model states are never trusted.
3. **The music never stops.**
   - If the AI fails, is slow or is offline, Autopilot's own rules take over for that song.
4. **Private by design.**
   - Only song titles, artists, genres and stats are sent to the AI provider. Never audio, sign-ins, files or the user's history beyond the songs in play.
   - Keys live in the macOS Keychain and are never logged.
5. **The model can only choose from menus.**
   - It returns IDs from the candidate list and names from the recipe menu, as validated JSON.
   - A hostile song title therefore cannot make it do anything else (prompt injection).
6. **Cheap.**
   - The deterministic ranker narrows candidates before the model sees them.
   - About 20 calls per hour. A per-session spending cap, and a running estimate shown in the UI.
7. **Testable.**
   - Every AI piece sits behind a protocol with a fake for tests.
   - Every decision is logged (no audio) so it can be replayed and scored offline.

## 4. What exists today (from the code map)

These are facts the design has to fit (file references as of 7a71039):

- **Track choice.** Autopilot always plays `queueAccess.nextUnplayed()`.
  - The call is in `AutopilotController.swift:835`, through the internal `AutopilotQueueAccess` protocol.
  - The unused rolling picker `SetPlanner.nextTrack(after:candidates:history:)` (`SetPlanner.swift:101`) can be reused.
- **Recipe choice.**
  - `makePlan` (`AutopilotController.swift:1043`) builds `TransitionConstraints` and calls `TransitionSelector.plan`.
  - `TransitionSelector.plan` runs choose → `RecipeFactory` → `MixPointFinder` → `RecipeValidator`, and falls back to a quick cut.
  - There is no protocol for an outside advisor; style and choice are hard-wired.
  - `makePlan` runs synchronously inside the 10 Hz tick.
- **Recipes.**
  - Kinds: eqBlend, filterSweep, echoOut, reverbWash, loopRoll, riserBuild, tempoRampBlend, quickCut, spinback, crossfade.
  - Recipes already schedule `FXEvent`s and lanes for fxWet, filter and playbackRate on the audio clock.
- **One-tap moves.**
  - Bass Drop, Echo Freeze and Vinyl Brake are `Task` loops timed with `Date()`, and Autopilot cancels them before a transition.
  - So AI "moments" must be **new recipe templates on the audio clock**, not calls to those buttons.
- **Queue.**
  - `QueueModel` persists to `queue.json`.
  - `QueueRefill` only re-picks from history and local files. It never discovers new streaming tracks.
- **YouTube Music.**
  - Tracks are identified by an 11-character videoID.
  - **There is no programmatic search**: search exists only in the visible web views.
  - The page script recognises "N plays" text but throws it away.
  - No views or likes are captured anywhere.
- **Analysis.**
  - Local files are analysed in full before play: grid, phrases, key, energy, loudness.
  - **YouTube tracks are analysed only live while playing** (BPM/phase and loudness). No key, energy or phrases.
  - Incoming streams get grid confidence 0 unless `beatMatchStreamingIncoming` is on.
- **Tempo.**
  - Local decks use varispeed, so the pitch changes with the tempo.
  - Stream decks set the HTML media element's `playbackRate`. `preservesPitch` is never set; WebKit's default is believed to keep the pitch, which needs verifying.
- **Secrets and network.**
  - No Keychain use yet.
  - The only `URLSession` call is an artwork fetch.
  - ATS is default (https) plus local networking, and the app is not sandboxed.

## 5. Architecture

New code lives in `Sources/LyraCore/AIDJ/` (pure logic, testable) and `Sources/LyraApp/AIDJ/` (UI, web views, Keychain).

```
 AI DJ sheet (genre, vibe, length, mode)
        │
        ▼
 AIDJSession ──── lookahead 3 ────► QueueModel (AI-picked items) ──► AutopilotController (unchanged loop)
   │   ▲                                                                   │
   │   └── feedback: More energy · Chill · Surprise me · Skip · Love       │ makePlan asks
   ▼                                                                       ▼
 CandidatePool ◄── Resolver (hidden YouTube Music search) ◄── SetPlanner (LLM)     TransitionAdvisor (precomputed advice)
   ▲                    ▲                                         ▲                       ▲
 PopularityService (page plays · YouTube Data API · Last.fm)     Ranker (deterministic + learned weights)   GenreProfile playbooks
                                                                  ▲
                                                           AIProvider (any key)
```

### 5.1 AI providers (any key)

- **`AIProvider` protocol:** `func complete(_ request: AIRequest) async throws -> AIResponse`.
  - A request is a system prompt, a user prompt, a JSON schema, a max token count and a timeout.
  - A response is the parsed JSON plus token usage.
- **`OpenAICompatibleProvider`** covers most providers through the Chat Completions format: a base URL, a key and a model name. Presets:

  | Preset | Base URL |
  |---|---|
  | OpenRouter | `https://openrouter.ai/api/v1` |
  | OpenAI | `https://api.openai.com/v1` |
  | Google Gemini | `https://generativelanguage.googleapis.com/v1beta/openai/` |
  | Groq | `https://api.groq.com/openai/v1` |
  | DeepSeek | `https://api.deepseek.com/v1` |
  | Ollama (local) | `http://localhost:11434/v1` |
  | LM Studio (local) | `http://localhost:1234/v1` |
  | Custom | any https URL (http only for localhost) |

- **`AnthropicProvider`** calls the Messages API (`https://api.anthropic.com/v1/messages`, `x-api-key`, `anthropic-version`) with plain HTTP, since there is no official Swift SDK. Suggested model: `claude-haiku-5-5` (fast and cheap enough for this job).
- **JSON handling.** Providers differ in schema support, so each provider uses the strongest mode it has:
  1. a JSON schema,
  2. otherwise plain JSON mode,
  3. otherwise a prompt plus parsing.
  - Then validate. On failure, retry once with the validation error. After that, fall back.
- **Settings ▸ AI DJ:**
  - provider, key, model;
  - **Test** (a 1-token call);
  - a session spending cap;
  - a plain list of what is sent.
- **`KeychainStore`:**
  - generic-password items under service `com.glassdeck.studio.ai`;
  - keys never written to `settings.json`, logs or crash output.

### 5.2 Finding songs: the Resolver

There is no search API, so the Resolver adds one:

- **Hidden search web view.** It loads `music.youtube.com/search?q=<artist title>` in an off-screen `WKWebView`, under the existing YouTube navigation allow-list. A page script reads the **Songs** shelf: videoID, title, artist, album, duration and the "N plays" text.
  - The Songs shelf is clean studio audio, which suits mixing better than music videos with skits.
- **Rules.**
  - Prefer the Songs shelf.
  - Reject live versions, covers, sped-up or nightcore versions, and anything over 8 minutes, unless asked for.
  - Match titles in Ge'ez script and in transliteration for Ethiopian songs.
- **Limits.**
  - One search at a time, roughly one a second.
  - Results cached for 30 days in `ai_cache.json`.
  - Page data is untrusted: lengths are capped and videoIDs validated.
- **Fallback.** With a YouTube Data API key, `search.list` can resolve a song too, but it costs 100 quota units, so it is used only when the page search fails.

### 5.3 Popularity

`PopularityService` merges the signals it has, caches them for 7 days, and turns them into scores normalised within each genre:

| Source | Signal | Key | Cost |
|---|---|---|---|
| YouTube Music page | "N plays" from the search row | none | free |
| YouTube Data API | `videos.list` statistics: viewCount, likeCount (50 videos per call) | optional, free | 1 unit per call, 10,000 units a day |
| Last.fm | `track.getInfo` listeners and playcount; `tag.getTopTracks` per genre | optional, free (non-commercial) | rate-limited, needs caching |

- **The score** is the within-genre percentile of log plays, plus like ratio and listeners when available.
- **Era normalisation.**
  - Old songs have fewer views, so percentiles are computed within era buckets.
  - Otherwise classic Ethiopian songs from the 60s and 70s would be buried under recent uploads.
  - The genre profile sets the era mix.

### 5.4 Genre profiles

Profiles are data, not code. They are versioned JSON in `Resources/AIDJ/genres/`, so a genre can be tuned without rebuilding logic. Each profile has:

- tempo range;
- energy-curve template;
- sub-styles and eras;
- seed tags (Last.fm) and seed hints for the model;
- harmonic matching on or off;
- how much beat-grid confidence it needs for long blends;
- a **transition playbook** (weights over recipe kinds and lengths);
- an **effects budget** (how many big moments per 10 minutes);
- "moment" types.

**Ethiopian (first).** Notes to check against real recordings during building:

- **Sub-styles:**
  - classic golden age (1960s–70s);
  - Ethio-jazz;
  - 80s–90s;
  - modern pop;
  - Ethio-electronic;
  - traditional and regional styles (Amhara eskista, Oromo, Tigrinya, Gurage).
  - The sheet offers two sliders: Classic ↔ Modern and Traditional ↔ Electronic.
- **Keys.**
  - Ethiopian music uses the qenet modes (tizita, bati, ambassel, anchihoye). They are pentatonic and often not equal-tempered on traditional instruments.
  - Lyra's Camelot key matching is therefore unreliable here, so it is **off** by default for this genre.
  - Recognising qenet modes is a later research item and a good data-science project.
- **Rhythm.**
  - Many songs have a triple or compound feel, and classic recordings by live bands drift in tempo.
  - So the playbook favours echo-outs, cuts on phrase boundaries and short filter blends.
  - Long beatmatched blends happen only when both songs have stable grids, usually modern productions.
- **Data.**
  - Last.fm coverage is thin, so YouTube plays carry most of the weight.
  - The model seeds artist and era lists, and the Resolver confirms each one.
- **Moments.**
  - An eskista peak segment.
  - A tizita cool-down.

**English genres:**

| Genre | Tempo | Transitions | Effects | Key matching |
|---|---|---|---|---|
| Pop | 95–130 | 16–32 beat EQ blends, filter sweeps, quick cuts on hooks | moderate | on |
| Hip-Hop/Rap | 80–100 (and double-time) | cuts on the downbeat, echo-out, spinback / brake cut, 4–8 beats | punchy, short | loose |
| R&B | 65–100 | smooth 16-beat blends, filter, reverb wash | light | on |
| Dance/EDM | 120–130 house, up to 150 | 32–64 beat blends, bass swap, riser build into the drop swap, loop roll | high at peaks | on |
| Rock | varied, live tempos | cuts, echo-out, short crossfades, rarely beatmatched | minimal | off |

### 5.5 Ranker

The ranker is deterministic and is the heart of the data-science work.

- **Features per candidate:**
  - popularity score;
  - fit to the current point on the energy curve (energy from analysis when known, otherwise from the model's estimate, marked low-confidence);
  - tempo distance;
  - key compatibility (when the profile uses it);
  - novelty (not played in this session or recently);
  - artist spacing;
  - era balance;
  - the user's past feedback on the artist and song.
- **Scoring.**
  - Starts as a weighted sum, with weights from the profile.
  - The weights then **learn from feedback**: Love, Skip, approve and swap in co-pilot. A Thompson-sampling bandit over the weights runs per genre, stored locally, with a Reset button.
- **Narrowing.** The ranker cuts the pool to the top ~40 before the model sees it, which keeps prompts small and cheap.

### 5.6 Set planner (LLM)

- **At session start**, it receives:
  - the genre profile, vibe text, length and mode;
  - the ranked candidates with their stats;
  - the constraints.

  It returns:
  - an **energy arc**: segments with target energy and moments;
  - the **first picks with reasons**.
- **Every song after that**, a small re-plan: given what played, the feedback and the next candidates, pick the next 1–3.
- **Discovery.** The model may name songs that are not in the pool yet. They go to the Resolver, and are only used once found and scored.
- **Validation.**
  - Every pick must be in the resolved pool.
  - Artist spacing and total length must hold.
  - Otherwise the pick is rejected and the ranker's top choice is used.

### 5.7 Transition advisor and new moments

- **New seam in Autopilot:** an optional `AutopilotTransitionAdvisor` protocol.
  - It returns `TransitionAdvice` for a pair of songs: preferred kinds (ranked), a length range, intensity 0–1, FX flavour, and an optional moment.
  - Advice is **precomputed asynchronously** when a song is queued and cached by `PlanKey`, because `makePlan` is synchronous.
  - `TransitionSelector` honours the advice only when constraints and the validator allow it; otherwise it behaves as today.
  - When no advisor is set, behaviour is exactly as today.
- **Who decides.**
  - The advisor uses the genre playbook deterministically.
  - The model is consulted only for **moments** (peaks, drops, the closing song) and in co-pilot mode, to explain the choice.
- **New recipe templates** in `RecipeFactory`, all on the audio clock:
  - `dropSwap`: the outgoing bass is cut, and the incoming song enters on its drop, with a Bass Drop-style hit.
  - `echoFreezeOut`.
  - `brakeCut`: a vinyl brake into a cut.
  - `filterBuild`: a high-pass build with a riser.
  - Each one is validated by `RecipeValidator` and covered by scheduler tests.

### 5.8 Session controller and UI

- **`AIDJSession`** (MainActor):
  - keeps 3 AI-picked items in `QueueModel`, marked as AI-picked with their reasons;
  - pauses `QueueRefill` while it runs;
  - reacts to feedback and re-plans;
  - logs every decision.
- **Co-pilot.**
  - A proposals card shows the next 3 with reasons, and Approve / Swap (alternatives) / Remove.
  - If nothing has been answered 60 seconds before the mix has to start, the setting decides:
    - **play the AI's pick** (default), or
    - **play my queue**.
- **AI DJ sheet:**
  - genre (Ethiopian, Pop, Hip-Hop/Rap, R&B, Dance/EDM, Rock);
  - sub-style and era sliders;
  - an optional vibe ("wedding after-party, high energy");
  - length (30, 60, 90 or 120 minutes, or endless);
  - mode;
  - an explicit-lyrics filter.
- **While it plays:**
  - a **DJ notes** panel ("Why this song", "Why this transition");
  - an energy-curve strip with "you are here";
  - the feedback keycaps (flat keycaps, LED light only, per the design rules).
- **Learn Lyra** gets an AI DJ lesson after this ships.

### 5.9 Better analysis for YouTube songs

Beautiful blends need a grid and energy for the incoming song before the mix. Three steps, all in memory (streamed audio is never written to disk):

1. **Remember.** Live analysis from any full play is stored in `CueStore`, so repeat songs mix better every time. The streaming plumbing already exists.
2. **Live key and energy on the tap.** Run chroma/key and energy analysis on the tap audio while a song plays, not just BPM and loudness.
3. **Pre-listen (to verify).**
   - About 40 seconds before the mix, play the incoming song **muted** from its mix-in point for 20–30 seconds, so the beat tracker locks. Then seek back and arm.
   - This is what a DJ does in headphones. It costs a little extra streaming, and it needs checking that YouTube playback tolerates it.
   - Until a song has a confident grid, the playbook treats it as unbeatmatched (echo-out, cut or short filter blend).

### 5.10 Key lock (WP7)

- **Streams (the main source).**
  - Set `preservesPitch = true` explicitly on the helper's media element, and measure that pitch holds across ±8%.
  - If WebKit's default already keeps the pitch, this is almost free.
- **Local files.**
  - Add `AVAudioUnitTimePitch` to `LocalDeckPlayer` when key lock is on.
  - Check CPU use and that the scheduler's playbackRate lanes stay sample-accurate.
  - A deck toggle, default on in AI DJ sets.

## 6. Evaluation harness (data science)

- **Decision log.**
  - Each session writes `ai_sessions/<date>.jsonl` with candidates, features, scores, picks, advice, the recipe used, feedback and timing.
  - No audio. Keys are never included.
  - **Export CSV** for notebooks.
- **Offline metrics:**
  - **Transition quality:** tempo gap, key compatibility when applicable, loudness match, phrase alignment, grid confidence.
  - **Set quality:** energy-curve fit (RMSE against the arc), artist repetition, mean popularity, novelty, era balance.
- **Online metrics:** skip rate, Love rate, and co-pilot approve/swap rate.
- **Replay.** Re-score a logged session with a new ranker or prompt. That gives A/B comparisons without playing anything.
- **Prompt tests.** A fixed set of sessions with a fake provider in unit tests. Real-provider runs happen only by hand, because they cost money.

## 7. Privacy and security review items

- **What is sent:** titles, artists, genre and stats, listed in Settings.
- **Keys:**
  - stored in the Keychain;
  - sent over https only, except a localhost model;
  - redacted from every log;
  - the Test call shows only success or failure.
- **Untrusted data.** Page data and model output are validated before use, and the model can only choose from menus.
- **Hidden web view.**
  - YouTube allow-list only.
  - No sign-in needed; it uses the same WebKit store as the YouTube tab.
  - No new entitlements.
- **Quotas.** Quota and rate-limit errors back off and fall back. They never stop the music.

## 8. Work packages

| WP | Package | Size | Depends on |
|---|---|---|---|
| A0 | Scaffold: frozen contracts | S | – |
| A1 | AI providers, Keychain, Settings ▸ AI DJ, Test button | M | A0 |
| A2 | Resolver (hidden search view and page script) and popularity (page plays, YouTube Data API, Last.fm), cache | L | A0 |
| A3 | Genre profiles (Ethiopian + 5), Ranker, feedback learning | M | A0 |
| A4 | Set planner and transition advisor (prompts, schemas, validators), advisor seam in Autopilot, new moment recipes | L | A0 |
| A5 | AIDJSession, AI DJ sheet, co-pilot card, DJ notes, feedback keycaps | L | A0 |
| A6 | Stream analysis: remember live analysis, live key/energy, pre-listen | M | A0 |
| A7 | Key lock (streams first, then local) | M | – |
| A8 | Decision log, CSV export, offline metrics, replay | S | A0 |

- **A0 freezes:** `AIProvider` and its request/response types, `TrackCandidate`, `PopularitySignals`, `GenreProfile`, `RankerFeatures`, `SetPlan`, `TransitionAdvice`, `AutopilotTransitionAdvisor`, `AIDJDecisionLog`, and fakes for each.
- **Rounds.** A1–A3 and A6–A8 can run in parallel, then A4–A5. Integration and a live check with real Ethiopian and English sets come after that.

## 9. Risks and open questions

- **Search page changes.** YouTube Music can change its page layout and break the Resolver. Mitigations: the script is small and tested against saved page fixtures, and the YouTube Data API fallback exists.
- **Beatmatching streams.** Until stream grids are confident, many transitions will be echo-outs or cuts. Pre-listen is the main fix and has to be proven.
- **Ethiopian rhythm and keys.** The playbook choices above are informed guesses until checked on real recordings.
- **Slow or weak models.** Local models may be slow. The plan works 2–3 songs ahead, and the ranker alone can run a decent set.
- **Cost.**
  - About 20 calls per hour, each with about 40 candidates. That is roughly 100k tokens an hour.
  - Cheap on fast models; the spending cap protects against surprises.
- **Terms.**
  - Personal mixing only, like the rest of Lyra.
  - Last.fm data is for non-commercial use.
  - YouTube Data API use must follow its terms.
