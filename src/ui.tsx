import { type ReactNode, useRef } from "react";
import { Image, type ImageSourcePropType, Pressable, ScrollView, type ScrollViewInstance, StyleSheet, Text, type TextProps, useWindowDimensions, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { Row } from "./checklist.ts";
import type { CheerLine } from "./cheers.ts";

/** The product's own look: always light, read in full sun. Sizes grow with the phone's setting. */
export const INK = "#0b0b0f";
export const SOFT = "#5c5b54";
export const RULE = "#dad9d3";
export const PAPER = "#f0efeb";
export const ORANGE = "#ff5a36";
export const RED = "#b3261e";
export const GREY = "#8a8982";

type Say = TextProps & { as?: keyof typeof words };

export const Say = ({ as = "text", style, ...rest }: Say) => <Text {...rest} style={[words[as], style]} />;

/**
 * A whole screen. What does not fit, with the largest letters or the smallest phone, is reached by scrolling.
 * `foot`: something at its foot has been asked, and it goes there by itself.
 */
export function Page({ children, foot = false }: { children: ReactNode; foot?: boolean }) {
  const { top, bottom } = useSafeAreaInsets();
  const scroll = useRef<ScrollViewInstance>(null);
  return (
    // The clock and the battery have their own strip: what is scrolled does not go under them.
    <View style={[styles.page, { paddingTop: top }]}>
      <ScrollView
        ref={scroll}
        onContentSizeChange={() => foot && scroll.current?.scrollToEnd()}
        contentContainerStyle={[styles.content, { paddingTop: 20, paddingBottom: bottom + 18 }]}
        keyboardShouldPersistTaps="handled"
        automaticallyAdjustKeyboardInsets
      >
        {children}
      </ScrollView>
    </View>
  );
}

/** Takes what follows it to the foot of the screen. */
export const Push = () => <View style={styles.push} />;

export const Card = ({ children, tight }: { children: ReactNode; tight?: boolean }) => (
  <View style={[styles.card, tight && styles.tight]}>{children}</View>
);

interface ButtonProps {
  title: string;
  onPress: () => void;
  /** `go` is the one thing to do in a screen, `dark` the big one while running, `bare` one that is hardly ever used. */
  kind?: "plain" | "go" | "dark" | "bare";
  size?: "normal" | "tall" | "huge" | "mini";
  disabled?: boolean;
  label?: string;
}

export function Button({ title, onPress, kind = "plain", size = "normal", disabled = false, label }: ButtonProps) {
  return (
    <Pressable
      onPress={onPress}
      disabled={disabled}
      accessibilityRole="button"
      accessibilityLabel={label ?? title}
      accessibilityState={{ disabled }}
      style={({ pressed }) => [styles.button, styles[kind], styles[size], pressed && styles.pressed, disabled && styles.off]}
    >
      <Text style={[words.button, kind === "dark" && { color: "#fff" }, kind === "bare" && words.bare, size === "huge" && words.huge]}>{title}</Text>
    </Pressable>
  );
}

/** With letters this large two things side by side leave each other no room for a whole word: one goes under the other. */
const useLarge = () => useWindowDimensions().fontScale > 1.3;

/** A question in the place where it was asked, so that a finger on the move does not have to look for it. */
export function Question({ text, no, yes, onNo, onYes }: { text: string; no: string; yes: string; onNo: () => void; onYes: () => void }) {
  const large = useLarge();
  return (
    <Card>
      <Say as="ask" accessibilityLiveRegion="polite">{text}</Say>
      <View style={[styles.two, large && styles.under]}>
        <View style={!large && styles.half}><Button title={no} onPress={onNo} size="tall" /></View>
        <View style={!large && styles.half}><Button title={yes} onPress={onYes} kind="dark" size="tall" /></View>
      </View>
    </Card>
  );
}

const MARKS: Record<Row["is"], { image: ImageSourcePropType; name: string }> = {
  ok: { image: require("../assets/ok.png"), name: "Bien" },
  warn: { image: require("../assets/warn.png"), name: "Atención" },
  todo: { image: require("../assets/todo.png"), name: "Pendiente" },
};

export function CheckRow({ row, first, children }: { row: Row; first: boolean; children?: ReactNode }) {
  const large = useLarge();
  const { image, name } = MARKS[row.is];
  return (
    <View style={[styles.row, !first && styles.line, large && styles.under]}>
      <View style={[styles.what, !large && styles.beside]} accessible accessibilityLabel={`${row.title}. ${name}: ${row.text}`}>
        <Image source={image} style={styles.mark} />
        <View style={styles.grow}>
          <Say as="title">{row.title}</Say>
          <Say as="sub" style={row.is === "warn" && words.bad}>{row.text}</Say>
        </View>
      </View>
      {children}
    </View>
  );
}

/** A sound to try: all of it is the button. The marks are drawn, because the phones make a coloured picture of the letter ▶. */
export function PlayRow({ line: { title, text, wrong, button }, onPress }: { line: CheerLine; onPress: () => void }) {
  return (
    <Pressable
      onPress={onPress}
      disabled={button === null}
      accessibilityRole="button"
      accessibilityLabel={`${button === "stop" ? "Parar" : "Oír"}: ${title}. ${text}`}
      accessibilityState={{ disabled: button === null }}
      style={({ pressed }) => [styles.button, styles.play, pressed && styles.pressed]}
    >
      <View style={[styles.disc, button === null && styles.off]}>
        <View style={button === "stop" ? styles.stop : styles.triangle} />
      </View>
      <View style={styles.grow}>
        <Say as="title">{title}</Say>
        <Say as="sub" style={wrong && words.bad}>{text}</Say>
      </View>
    </Pressable>
  );
}

export const words = StyleSheet.create({
  text: { fontFamily: "Rubik", fontSize: 16, lineHeight: 23, color: INK },
  h: { fontFamily: "Rubik", fontSize: 21, lineHeight: 26, fontWeight: "700", color: INK },
  sub: { fontFamily: "Rubik", fontSize: 14, lineHeight: 20, color: SOFT },
  lab: { fontFamily: "Rubik", fontSize: 13, lineHeight: 18, fontWeight: "600", color: SOFT },
  title: { fontFamily: "Rubik", fontSize: 16, lineHeight: 21, fontWeight: "600", color: INK },
  ask: { fontFamily: "Rubik", fontSize: 17, lineHeight: 23, fontWeight: "600", color: INK },
  big: { fontFamily: "Rubik", fontSize: 23, lineHeight: 30, fontWeight: "600", color: INK },
  button: { fontFamily: "Rubik", fontSize: 16, lineHeight: 20, fontWeight: "600", color: INK, textAlign: "center" },
  huge: { fontSize: 22, lineHeight: 27 },
  bare: { fontSize: 15, fontWeight: "500", color: SOFT },
  bad: { color: RED, fontWeight: "600" },
  mono: { fontSize: 13, lineHeight: 19, color: INK, fontFamily: "Rubik" },
});

const styles = StyleSheet.create({
  page: { flex: 1, backgroundColor: PAPER },
  content: { flexGrow: 1, paddingHorizontal: 18, gap: 12 },
  push: { flexGrow: 1 },
  card: { backgroundColor: "#fff", borderRadius: 16, paddingVertical: 14, paddingHorizontal: 16, gap: 6 },
  tight: { paddingVertical: 4, gap: 0 },
  button: { minHeight: 48, borderRadius: 14, borderWidth: 1, borderColor: RULE, backgroundColor: "#fff", paddingVertical: 8, paddingHorizontal: 12, justifyContent: "center" },
  plain: {},
  go: { backgroundColor: ORANGE, borderColor: ORANGE },
  dark: { backgroundColor: INK, borderColor: INK },
  bare: { backgroundColor: "transparent", borderColor: "transparent" },
  normal: {},
  tall: { minHeight: 58 },
  huge: { minHeight: 72, borderRadius: 18 },
  mini: { minHeight: 44, minWidth: 44, paddingHorizontal: 16 },
  pressed: { opacity: 0.6 },
  off: { opacity: 0.4 },
  two: { flexDirection: "row", gap: 8, marginTop: 6 },
  half: { flex: 1 },
  row: { flexDirection: "row", alignItems: "center", gap: 8, paddingVertical: 11 },
  under: { flexDirection: "column", alignItems: "stretch" },
  line: { borderTopWidth: 1, borderTopColor: RULE },
  play: { flexDirection: "row", alignItems: "center", justifyContent: "flex-start", gap: 12, minHeight: 58, paddingHorizontal: 10 },
  disc: { width: 36, height: 36, borderRadius: 18, backgroundColor: INK, alignItems: "center", justifyContent: "center" },
  // Its middle is a little to the right of its box's.
  triangle: { marginLeft: 3, borderTopWidth: 7, borderBottomWidth: 7, borderLeftWidth: 12, borderTopColor: "transparent", borderBottomColor: "transparent", borderLeftColor: "#fff" },
  stop: { width: 12, height: 12, borderRadius: 2, backgroundColor: "#fff" },
  what: { flexDirection: "row", gap: 12 },
  beside: { flex: 1 },
  mark: { width: 22, height: 22, marginTop: 1 },
  grow: { flex: 1 },
});
