import Constants from "expo-constants";
import { Linking, Platform, StyleSheet, Text, TextInput, View } from "react-native";

import { cleanCode, CODE_LENGTH } from "./code.ts";
import { Button, Card, GREY, INK, ORANGE, Page, Push, Say, SOFT, words } from "./ui.tsx";

interface Props {
  code: string;
  onCode: (code: string) => void;
  onLink: () => void;
  busy: boolean;
  /** What went wrong, or that the server has ended the link. */
  notice: string | null;
  onShare: (() => void) | null;
}

export function LinkScreen({ code, onCode, onLink, busy, notice, onShare }: Props) {
  const complete = code.length === CODE_LENGTH;
  return (
    <Page>
      <Say as="h" accessibilityRole="header">HRun Live · Voz</Say>
      <Say>Te leo en voz alta lo que te llega al reloj.</Say>
      <Card>
        <Say as="lab" importantForAccessibility="no" accessibilityElementsHidden>Código de tu copiloto</Say>
        <Code code={code} onCode={onCode} onDone={() => complete && !busy && onLink()} />
      </Card>
      <Button title={busy ? "Enlazando…" : "Enlazar"} kind="go" onPress={onLink} disabled={!complete || busy} />
      {notice !== null && <Say style={words.bad} accessibilityLiveRegion="assertive" accessibilityRole="alert">{notice}</Say>}
      <Say as="sub">O escanea el QR de la página de tu copiloto con la cámara.</Say>
      <Push />
      {onShare && <Button title="Compartir el informe" kind="bare" onPress={onShare} />}
      <Text style={[words.sub, styles.link]} accessibilityRole="link" onPress={() => Linking.openURL(`${Constants.expoConfig?.extra?.liveUrl}/privacidad`)}>Privacidad</Text>
    </Page>
  );
}

/**
 * Eight boxes to look at, and over them one invisible field to write and paste in: a screen reader finds
 * one field with one name, and not eight.
 */
function Code({ code, onCode, onDone }: { code: string; onCode: (code: string) => void; onDone: () => void }) {
  return (
    <View style={styles.boxes}>
      <View style={styles.row} pointerEvents="none" importantForAccessibility="no-hide-descendants" accessibilityElementsHidden>
        {Array.from({ length: CODE_LENGTH }, (_, at) => (
          <View key={at} style={[styles.pair, at === 4 && styles.second]}>
            {at === 4 && <Text style={styles.dash} allowFontScaling={false}>-</Text>}
            <View style={[styles.box, at === code.length && styles.now]}>
              <Text style={styles.letter} allowFontScaling={false}>{code[at] ?? ""}</Text>
            </View>
          </View>
        ))}
      </View>
      <TextInput
        style={styles.field}
        value={code}
        onChangeText={(typed) => onCode(cleanCode(typed))}
        onSubmitEditing={onDone}
        accessibilityLabel="Código de tu copiloto"
        accessibilityHint="Ocho letras y números"
        autoCapitalize="characters"
        autoCorrect={false}
        autoComplete="off"
        spellCheck={false}
        returnKeyType="done"
        // Android's keyboards rewrite the word they are guessing, and the letters came out twice.
        keyboardType={Platform.OS === "android" ? "visible-password" : "default"}
        caretHidden
        selectionColor="transparent"
        underlineColorAndroid="transparent"
      />
    </View>
  );
}

const styles = StyleSheet.create({
  boxes: { marginTop: 4, height: 50, justifyContent: "center" },
  row: { flexDirection: "row", gap: 5 },
  pair: { flex: 1, flexDirection: "row", alignItems: "center" },
  second: { flex: 1.35 },
  dash: { fontFamily: "Rubik", fontSize: 23, fontWeight: "600", color: SOFT, width: 12, textAlign: "center" },
  box: { flex: 1, height: 48, borderRadius: 9, borderWidth: 1.5, borderColor: GREY, backgroundColor: "#fff", alignItems: "center", justifyContent: "center" },
  now: { borderColor: ORANGE, borderWidth: 2.5 },
  letter: { fontFamily: "Rubik", fontSize: 23, fontWeight: "600", color: INK },
  field: { position: "absolute", top: 0, bottom: 0, left: 0, right: 0, color: "transparent", fontSize: 16, padding: 0 },
  link: { textAlign: "center", textDecorationLine: "underline", paddingVertical: 12, paddingHorizontal: 24, alignSelf: "center" },
});
