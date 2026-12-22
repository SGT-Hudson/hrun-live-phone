import { requireNativeModule } from "expo";

/**
 * How the iPhone produces the voice, to find one that goes on with the screen locked. A: the voice
 * speaks by itself. B: the voice is rendered and played as ordinary audio. C: B, with a silent loop that
 * keeps the audio session active between messages. Android has one way and always says A.
 */
export type Variant = "A" | "B" | "C";

export const VARIANTS: readonly Variant[] = ["A", "B", "C"];

/** What the native half (Kotlin on Android, Swift on iPhone) offers to the screen. */
export interface RaceStatus {
  running: boolean;
  /** A test was running and the phone closed the app without it coming back. */
  cut: boolean;
  hasLog: boolean;
  address: string;
  keepAwake: boolean;
  /** The way of speaking of the last test. Always "A" on Android. */
  variant: Variant;
  /** "ok", or the kind of error of the last request. */
  answer: string | null;
  answeredAgoMs: number | null;
  text: string | null;
  /** The last thing that happened to that message: say, said, sayfail or drop. */
  textState: string | null;
  lateMs: number | null;
  voice: string | null;
  battery: number;
  /** Android: the app is left out of the battery saving. Always null on iPhone. */
  exempt: boolean | null;
}

interface RaceModule {
  start(address: string, keepAwake: boolean, variant: Variant): void;
  stop(): void;
  testVoice(variant: Variant): void;
  status(): RaceStatus;
  /** The whole log of the last test, one JSON object per line; empty when there is none. */
  readLog(): Promise<string>;
}

export default requireNativeModule<RaceModule>("Race");
