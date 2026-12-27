import { requireNativeModule } from "expo";

/**
 * How the iPhone produces the voice, to find one that goes on with the screen locked. A: the voice
 * speaks by itself. B: the voice is rendered and played as ordinary audio. C: B, with a silent loop that
 * keeps the audio session active between messages. Android has one way and always says A.
 */
export type Variant = "A" | "B" | "C";

export const VARIANTS: readonly Variant[] = ["A", "B", "C"];

export interface RaceStatus {
  /** The race this phone is linked to, as the server's JSON (`src/session.ts` reads it); null when it is not linked. */
  session: string | null;
  /** The code it was linked with. */
  code: string | null;
  /** Why it is not linked any more, when the server said so: another phone took its place, or the race is over. */
  ended: "unlinked" | "over" | null;
  /** From «Empezar» to «Terminar», even while the phone has the app closed. */
  running: boolean;
  /** In a race: how long without an answer, counted from «Empezar» if there has been none. */
  silentMs: number | null;
  answeredAgoMs: number | null;
  /** Whether the last call was answered; null before the first. */
  answers: boolean | null;
  /** The last message that sounded. `at` is the server's time. */
  last: { text: string; at: number } | null;
  /** How much of «Silenciar» is left. */
  mutedMs: number;
  /** Where the voice comes out. Through the phone's own speaker it says nothing. */
  output: "bluetooth" | "wire" | "speaker" | "other";
  /** In a race: what is given to the voice is not heard. */
  voiceFails: boolean;
  battery: number | null;
  hasLog: boolean;
  variant: Variant;
  keepAwake: boolean;
  version: string;
}

/** A voice cheer that somebody recorded before the start, for him to try the sound. */
export interface TestCheer {
  id: number;
  who: string;
  /** How long it lasts. */
  ms: number;
  /** When it was recorded, by the server's clock. */
  made: number;
  heard: boolean;
  /** `coming`: its sound is not on the phone yet. */
  is: "coming" | "ready" | "playing" | "failed";
}

/** What the checklist looks at. Null where the phone has no such thing. */
export interface RaceChecks {
  output: RaceStatus["output"];
  outputName: string | null;
  music: boolean;
  /** On the iPhone, as it was the last time that the voice sounded: iOS does not say it at any other moment. */
  volume: number | null;
  /** Low Power Mode on the iPhone, the battery saver on Android. */
  saver: boolean;
  plugged: boolean;
  trial: "speaking" | "said" | "failed" | null;
  cheers: TestCheer[];
  /** iPhone. */
  location: "granted" | "denied" | "ask" | null;
  /** Android: notifications, and being left out of the battery saving. */
  notices: boolean | null;
  exempt: boolean | null;
}

/** What the native half (Kotlin on Android, Swift on iPhone) offers to the screens. It keeps the key: nothing here gives it back. */
interface RaceModule {
  /** The link it had, if any, is undone first, as with `unlink`. */
  link(address: string, key: string, session: string, code: string): Promise<void>;
  /** Erases the key at once and tells the server as soon as it can, while the app is open. */
  unlink(): Promise<void>;
  /** Linked and waiting: tells the server so, and learns whether it answers. */
  ask(): Promise<void>;
  start(): Promise<void>;
  stop(): Promise<void>;
  repeatLast(): Promise<void>;
  /** Zero minutes brings the voice back. */
  mute(minutes: number): Promise<void>;
  testVoice(): Promise<void>;
  /** Plays a test cheer as in the race, who it is of and then its sound; the one that sounds is stopped. */
  playTest(id: number): Promise<void>;
  status(): RaceStatus;
  checks(): RaceChecks;
  /** The whole log of the last race, one JSON object per line; empty when there is none. */
  readLog(): Promise<string>;
  setVariant(variant: Variant): Promise<void>;
  setKeepAwake(on: boolean): Promise<void>;
  askForLocation(): Promise<void>;
  askForExemption(): Promise<void>;
}

export default requireNativeModule<RaceModule>("Race");
