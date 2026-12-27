import { useEffect, useState } from "react";
import { Platform, Pressable, StyleSheet, Switch, View } from "react-native";

import Race, { type RaceStatus, type Variant, VARIANTS } from "../modules/race";
import { summaryOf, writeReport } from "./report.ts";
import { Button, Card, INK, Page, RULE, Say } from "./ui.tsx";

/** What each way of speaking does, for the test that chooses one. */
const WAYS: Record<Variant, string> = {
  A: "La voz del iPhone habla directamente.",
  B: "La voz se genera aparte y suena como cualquier audio.",
  C: "Como B, y un silencio continuo mantiene el audio activo.",
};

interface Props {
  status: RaceStatus;
  onBack: () => void;
  onShare: (() => void) | null;
}

export function DetailsScreen({ status, onBack, onShare }: Props) {
  const [report, setReport] = useState<string | null>(null);
  useEffect(() => {
    void Race.readLog().then((log) => setReport(summaryOf(writeReport(log))));
  }, []);

  return (
    <Page>
      <View style={styles.back}><Button title="‹ Volver" label="Volver" kind="bare" size="mini" onPress={onBack} /></View>
      <Say as="h" accessibilityRole="header">Detalles</Say>

      {Platform.OS === "ios" && (
        <Card>
          <Say as="title">Manera de hablar</Say>
          <View style={styles.options} accessibilityRole="radiogroup">
            {VARIANTS.map((one) => (
              <Pressable
                key={one}
                onPress={() => void Race.setVariant(one)}
                accessibilityRole="radio"
                accessibilityLabel={`${one}. ${WAYS[one]}`}
                accessibilityState={{ selected: one === status.variant }}
                style={[styles.option, one === status.variant && styles.chosen]}
              >
                <Say as="button" style={one === status.variant && styles.chosenText}>{one}</Say>
              </Pressable>
            ))}
          </View>
          <Say as="sub">{WAYS[status.variant]}</Say>
        </Card>
      )}

      {Platform.OS === "android" && (
        <Card>
          <View style={styles.setting}>
            <View style={styles.grow}>
              <Say as="title">Mantener despierto el procesador</Say>
              <Say as="sub">Con el móvil bloqueado y sin música, sin esto los mensajes pueden llegar tarde. Gasta algo más de batería.</Say>
            </View>
            <Switch
              value={status.keepAwake}
              onValueChange={(on) => void Race.setKeepAwake(on)}
              trackColor={{ true: INK, false: RULE }}
              thumbColor="#fff"
              accessibilityLabel="Mantener despierto el procesador"
              style={styles.touch}
            />
          </View>
        </Card>
      )}

      {onShare && report !== null && (
        <Card>
          <Say as="mono" selectable>{report}</Say>
        </Card>
      )}
      {onShare && <Button title="Compartir el informe" onPress={onShare} />}
      <Say as="sub">{`HRun Live ${status.version}`}</Say>
    </Page>
  );
}

const styles = StyleSheet.create({
  back: { alignItems: "flex-start", marginLeft: -16 },
  options: { flexDirection: "row", gap: 8 },
  option: { minWidth: 56, minHeight: 48, borderRadius: 14, borderWidth: 1, borderColor: RULE, alignItems: "center", justifyContent: "center" },
  chosen: { backgroundColor: INK, borderColor: INK },
  chosenText: { color: "#fff" },
  setting: { flexDirection: "row", alignItems: "center", gap: 12 },
  grow: { flex: 1 },
  touch: { minWidth: 48, minHeight: 48 },
});
