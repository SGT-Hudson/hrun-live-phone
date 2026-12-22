# phone: the test app

An instrument, not a product. It answers one question before the real app is designed: **with the
screen locked, music in another app and mobile data, does every message sound for five hours, how
late, does the phone put the app to sleep, and how much battery goes?**

It lives in `phone/` and not in `app/` because Next.js takes a root folder called `app/` as the web's
routes. The web then builds without an error and serves only a 404.

The root's lint, typecheck, tests and build do not look in here, and nothing here reads from the root.
The app holds no key and no address, has no telemetry, and never talks to the real server.

## Pieces

| Where | What |
|---|---|
| `App.tsx` | The one screen, in Spanish |
| `src/report.ts` | From the log to the report. Pure, with tests |
| `modules/race/` | The part that works during the race, as a local Expo module |
| `modules/race/race-rules.cases.json` | Which message is new, which has expired, what time it is on the server. Kotlin and Swift both run these cases |
| `modules/race/android/` | Kotlin: foreground service, voice, log |
| `modules/race/ios/` | Swift. **Not compiled for iPhone and never run** |
| `modules/race/ios-tests/` | The Swift that runs on Linux: the shared rules, and `Speaker.swift` against stand-ins for AVFoundation |
| `tools/test-server.mjs` | The test address |
| `tools/test-address/` | The same address on public https, as the Vercel project `hrun-live-prueba` (deleted after the 10-01 test) |
| `tools/build-apk.sh` | The APK |
| `tools/mirror.sh`, `tools/mirror-ios.yml` | The iPhone build: a snapshot of this folder goes to the public repo `SGT-Hudson/hrun-live-phone`, where GitHub's Macs build it for free (this account's private repos are blocked by billing). Deleted or made private after the race |
| `docs/ios-build.workflow.yml` | Draft of the build on one of GitHub's Macs. It is not in `.github/`, so it does not run |

## Commands

Node 22.18 or later (`nvm use 22`).

- `npm ci`, then `npm run typecheck` and `npm test`
- `npm run server -- --every 60`
- `npm run apk` needs JDK 17 and the Android SDK in `~/Android/Sdk` or `ANDROID_HOME`. It also runs the
  Kotlin tests. The first time it downloads about 5 GB and takes a good while.
- Swift rules, with any Swift compiler, from `modules/race`:
  `swiftc ios/RaceRules.swift ios-tests/main.swift -o /tmp/race-rules && /tmp/race-rules race-rules.cases.json`
- The voice variants, with a Swift 6 compiler for Linux (not on a Mac, where the real AVFoundation is
  the check), from `modules/race`: `ios-tests/check-speaker.sh`. It compiles `Speaker.swift` and
  `RaceStore.swift` against `ios-tests/stand-ins/AVFoundation.swift`, whose declarations are copied from
  Apple's pages, and runs `ios-tests/speaker/main.swift`. That checks the bookkeeping of the three
  variants, not how iOS behaves. `RaceRunner.swift` and `RaceModule.swift` are not compiled by it, only
  parsed (`swiftc -parse ios/RaceModule.swift ios/RaceRunner.swift`), so their types are unchecked. The
  toolchain for Ubuntu 24.04 also wants `libncurses.so.6`: `apt download libncurses6`, unpack it with
  `dpkg-deb -x` and point `LD_LIBRARY_PATH` at it, without installing anything.

`android/` and `ios/` are generated: change `app.json` or the module, never them. The APK is a release
build, so it carries its JavaScript and needs no development server. It is signed with a throwaway key
that the script makes in `.signing/`. With another key the phone asks to uninstall first, and that
deletes the logs.

## How it works

Every 5 s it asks `GET <address>?since=<last id>` and gets:

```json
{ "now": 1797411901000, "every": 300000, "last": 5991372, "next": 1797411900000,
  "messages": [{ "id": 5991372, "made": 1797411600000, "expires": 1797411720000, "text": "…" }] }
```

Times are the server's, in milliseconds. Without `since` there are no messages, only the id to start
from. The phone works out the server's time from `now` and its own time since boot, so its clock can be
wrong or change. The last id is saved before speaking: after a crash a message may be lost, but it is
never said twice.

**Android.** Foreground service of type `mediaPlayback`. It has no daily limit (`dataSync` is cut at
six hours), and it is the one that the rules of Android 17 for [background audio][bg] ask for. The
music goes down with `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`, like a navigator. A foreground service does
not keep the processor awake: Android's guide says to [take a wake lock][awake] if that would spoil the
work. Here it is a switch on the screen, off by default and written in the log, so that the test says
whether it is needed.

**iPhone.** Rough background location plus `CLBackgroundActivitySession`, with an audio session that is
active only while a message sounds.

The voice can sound in three ways, so that one build serves the street test if the first one fails with
the screen locked. The screen shows a switch «Voz: A / B / C» on the iPhone only. It is saved like
`keepAwake`, goes to `start`, and is used by «Probar la voz» too, which is off on the iPhone during a
test because it would take the audio session from the test's voice:

- **A.** `AVSpeechSynthesizer` speaks by itself with the es-ES voice, on the app's own session.
- **B.** The same synthesiser renders to buffers (`write(_:toBufferCallback:)`), and `AVAudioEngine` plays
  them as ordinary audio. Each buffer is copied as 32-bit float at the synthesiser's own rate, the player
  is connected with that format, and the mixer resamples. The empty buffer ends the utterance. `say` is
  written when the first buffer starts to play and `said` when the last one has been played, so lateness
  compares with A. A message that has not ended 10 s after the end of its sound is given up
  (`sayfail`, `no end`), so that a stuck one does not silence the rest of the test.
- **C.** B, plus a silent loop on a session that mixes and lowers nothing (`.mixWithOthers`), started at
  «Empezar» and kept between messages. For each run of messages the session is let go, set to
  `.duckOthers` and activated again; afterwards it goes back to mixing and the loop. After a call ends or
  the output changes the loop is put back. That is the only thing that A and B do not do.

The queue is the same in the three: one at a time, an expired message dropped at its turn, `since`
saved before speaking. Android has one way and logs it as `A`, and the switch is not shown there.

**The log.** One JSON object per line in the app's private folder, each written in one go, so a crash
does not take it. `t` is the phone's clock, `m` the time since boot, `s` the server's time.

| `e` | What |
|---|---|
| `start`, `restart`, `stop`, `found dead`, `destroyed` | The test. `variant` is the way of speaking (A, B, C). `restart` is Android bringing the service back; `exit` is why it had ended |
| `phone`, `voice` | What it runs on, and with which voice. `voice` carries `variant` too |
| `base` | First answer: from here on, when each message has to be made |
| `req` | A request: `ok`, `ms`, and `why` when it fails |
| `msg`, `say`, `said`, `sayfail`, `drop` | A message: arrived, starts to sound, finished, failed, expired. All but `msg` carry `variant`. On the iPhone in B and C, `say` carries `format`, what the synthesiser gave (`22050 Hz 1 ch int16 interleaved`), and `sayfail` says `nothing rendered`, `no end`, `audio stopped` (the player was stopped before the end), `format changed`, `engine not started` or `not converted`, with `scheduled`, `played`, `rendered` and `ms` to tell how far it got |
| `asleep` | The app did nothing for more than 15 s; `cpu` is how much of it the processor was suspended |
| `gap` | More than 15 s between two answers |
| `bat` | Every minute. `slept` is how long the processor has been suspended since boot |
| `screen`, `app`, `doze`, `saver`, `net`, `audio` | What the phone does. In B and C `audio` also says `engine stopped`, and in C `silence playing`, `silence not playing` or `silence not deactivated` |

The report says which variant it measured («Variante de voz»), from `start` or else from the voice's
lines; a log from before the variants says «—».

What the log cannot know is whether a person heard it. `say` comes from the voice engine, and Android
17 can silence an app without telling it. That is why each message carries its number and its hour.

## The outdoor test needs the address on the internet

Not done: it needs the owner's permission. `answer(now, since, times)` in the test server keeps no
state, so any host that runs a function per request is enough: a small separate project (not the web of
this repo), one route that returns `answer(Date.now(), sinceOf(request.url), …)`, and `https`. There is
nothing private in it. It would take about 3,600 requests per phone in a test of five hours. Delete it
afterwards. The app needs no change: the address is typed on its screen.

[bg]: https://developer.android.com/about/versions/17/changes/bg-audio
[awake]: https://developer.android.com/develop/background-work/background-tasks/awake
