/** Times and durations as the screens say them. */

const two = (value: number) => String(value).padStart(2, "0");

/** How long something has lasted, in one or two words: «3 s», «2 min», «1 h 5 min». */
export function ago(ms: number): string {
  const seconds = Math.max(0, Math.floor(ms / 1000));
  if (seconds < 60) return `${seconds} s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min`;
  return minutes % 60 === 0 ? `${minutes / 60} h` : `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}

/** What is left, for a countdown: «3:40». It says 0:01 until the very end. */
export function left(ms: number): string {
  const seconds = Math.max(0, Math.ceil(ms / 1000));
  return `${Math.floor(seconds / 60)}:${two(seconds % 60)}`;
}

/** The hour on the phone's own clock and place: «8:30», «11:08». */
export function hour(ms: number): string {
  const date = new Date(ms);
  return `${date.getHours()}:${two(date.getMinutes())}`;
}
