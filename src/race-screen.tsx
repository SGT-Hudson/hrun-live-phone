import { useState } from "react";
import { StyleSheet, View } from "react-native";

import Race, { type RaceStatus } from "../modules/race";
import { raceState } from "./screen.ts";
import type { Session } from "./session.ts";
import { hour, left } from "./text.ts";
import { Button, Card, ORANGE, Page, Push, Question, RED, Say } from "./ui.tsx";

const MUTE_MIN = 5;

interface Props {
  status: RaceStatus;
  session: Session | null;
  onStop: () => void;
  onDetails: () => void;
}

export function RaceScreen({ status, session, onStop, onDetails }: Props) {
  const [stopping, setStopping] = useState(false);
  const { wrong, title, detail } = raceState(status);
  const { last, mutedMs, battery } = status;
  return (
    <Page foot={stopping}>
      {session && <Say as="sub">{session.label}</Say>}
      <View>
        <View style={styles.state}>
          <View style={[styles.dot, wrong && styles.wrong]} />
          <Say as="h" accessibilityRole="header" accessibilityLiveRegion="polite" style={styles.grow}>{title}</Say>
        </View>
        <Say as="sub">{detail}</Say>
      </View>
      <Card>
        <Say as="lab">{last ? `Lo último que te he leído · ${hour(last.at)}` : "Lo último que te he leído"}</Say>
        <Say as="big">{last?.text ?? "Todavía nada."}</Say>
      </Card>
      <Button title="Repetir el último" kind="dark" size="huge" disabled={last === null} onPress={() => void Race.repeatLast()} />
      <Button
        title={mutedMs > 0 ? `Quitar silencio · quedan ${left(mutedMs)}` : `Silenciar ${MUTE_MIN} min`}
        size="tall"
        onPress={() => void Race.mute(mutedMs > 0 ? 0 : MUTE_MIN)}
      />
      <Push />
      {stopping ? (
        <Question text="¿Terminar? Dejo de leerte mensajes." no="Seguir" yes="Terminar" onNo={() => setStopping(false)} onYes={onStop} />
      ) : (
        <Button title="Terminar" size="tall" onPress={() => setStopping(true)} />
      )}
      <Button title={battery === null ? "Detalles" : `Batería ${battery} % · Detalles`} kind="bare" onPress={onDetails} />
    </Page>
  );
}

const styles = StyleSheet.create({
  state: { flexDirection: "row", alignItems: "center", gap: 8 },
  dot: { width: 10, height: 10, borderRadius: 5, backgroundColor: ORANGE },
  wrong: { backgroundColor: RED },
  grow: { flex: 1 },
});
