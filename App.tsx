import { File, Paths } from "expo-file-system";
import * as Sharing from "expo-sharing";
import { useEffect, useState } from "react";
import {
  Alert,
  AppState,
  Button,
  PermissionsAndroid,
  Platform,
  Pressable,
  ScrollView,
  StatusBar,
  StyleSheet,
  Switch,
  Text,
  TextInput,
  View,
} from "react-native";

import Race, { type RaceStatus, type Variant, VARIANTS } from "./modules/race";
import { cleanAddress } from "./src/address.ts";
import { duration, writeReport } from "./src/report.ts";

/** The native status once a second, and only while somebody is looking. */
function useRaceStatus(): [RaceStatus, () => void] {
  const [status, setStatus] = useState(() => Race.status());
  const refresh = () => setStatus(Race.status());
  useEffect(() => {
    const timer = setInterval(() => {
      if (AppState.currentState === "active") refresh();
    }, 1000);
    return () => clearInterval(timer);
  }, []);
  return [status, refresh];
}

export default function App() {
  const [status, refresh] = useRaceStatus();
  const [typed, setTyped] = useState(status.address);
  const [keepAwake, setKeepAwake] = useState(status.keepAwake);
  const [variant, setVariant] = useState(status.variant);

  async function start() {
    const address = cleanAddress(typed);
    if (!address) return Alert.alert("Esa dirección no vale", "Tiene que ser como http://192.168.1.40:8787");
    if (Platform.OS === "android" && Number(Platform.Version) >= 33) {
      await PermissionsAndroid.request(PermissionsAndroid.PERMISSIONS.POST_NOTIFICATIONS!);
    }
    Race.start(address, keepAwake, variant);
    refresh();
  }

  function stop() {
    Alert.alert("¿Terminar la prueba?", "Después podrás compartir el informe.", [
      { text: "Seguir", style: "cancel" },
      {
        text: "Terminar",
        onPress: () => {
          Race.stop();
          refresh();
        },
      },
    ]);
  }

  async function share() {
    try {
      const file = new File(Paths.cache, "informe-prueba-de-voz.txt");
      file.create({ overwrite: true });
      file.write(writeReport(await Race.readLog()));
      await Sharing.shareAsync(file.uri, { mimeType: "text/plain", dialogTitle: "Compartir el informe" });
    } catch (error) {
      Alert.alert("No se ha podido compartir", String(error));
    }
  }

  return (
    <ScrollView contentContainerStyle={styles.page} keyboardShouldPersistTaps="handled">
      <StatusBar barStyle="dark-content" />
      <Text style={styles.title}>Prueba de voz</Text>

      <Text style={styles.text}>Dirección de prueba</Text>
      <TextInput
        style={styles.input}
        value={typed}
        onChangeText={setTyped}
        editable={!status.running}
        placeholder="http://192.168.1.40:8787"
        placeholderTextColor="#777"
        autoCapitalize="none"
        autoCorrect={false}
        keyboardType="url"
        accessibilityLabel="Dirección de prueba"
      />

      {Platform.OS === "android" && (
        <View style={styles.row}>
          <Text style={[styles.text, styles.grow]}>Mantener despierto el procesador</Text>
          <Switch
            value={keepAwake}
            onValueChange={setKeepAwake}
            disabled={status.running}
            accessibilityLabel="Mantener despierto el procesador"
          />
        </View>
      )}

      {Platform.OS === "ios" && (
        <View>
          <View style={styles.row} accessibilityRole="radiogroup">
            <Text style={styles.text}>Voz:</Text>
            {VARIANTS.map((one) => (
              <Pressable
                key={one}
                onPress={() => setVariant(one)}
                disabled={status.running}
                accessibilityRole="radio"
                accessibilityLabel={`Voz ${one}`}
                accessibilityState={{ selected: one === variant, disabled: status.running }}
                style={[styles.option, one === variant && styles.chosen, status.running && styles.off]}
              >
                <Text style={[styles.text, one === variant && styles.chosenText]}>{one}</Text>
              </Pressable>
            ))}
          </View>
          <Text style={styles.hint}>{HINTS[variant]}</Text>
        </View>
      )}

      <View style={styles.buttons}>
        {/* On the iPhone a second voice during a test would take the audio session from the first. */}
        <Button
          title="Probar la voz"
          onPress={() => Race.testVoice(variant)}
          disabled={Platform.OS === "ios" && status.running}
        />
        {status.running ? (
          <Button title="Terminar" color="#b00020" onPress={stop} />
        ) : (
          <Button title="Empezar" onPress={start} />
        )}
        <Button title="Compartir el informe" onPress={share} disabled={!status.hasLog} />
      </View>

      <Text style={styles.text}>{describe(status).join("\n")}</Text>
    </ScrollView>
  );
}

/** One line under the switch: what each way of speaking does. */
const HINTS: Record<Variant, string> = {
  A: "La voz del iPhone habla directamente.",
  B: "La voz se genera aparte y suena como cualquier audio.",
  C: "Como B, y un silencio continuo mantiene el audio activo.",
};

const TEXT_STATES: Record<string, string> = {
  say: "sonando",
  said: "dicho",
  sayfail: "la voz ha fallado",
  drop: "no se dijo: había caducado",
};

function describe(status: RaceStatus): string[] {
  const { answer, answeredAgoMs, text, textState, lateMs, voice, battery, exempt } = status;
  const lines = [
    status.running ? "EN MARCHA" : status.cut ? "LA PRUEBA SE CORTÓ: el móvil cerró la app" : "Parada",
    `Última respuesta del servidor: ${answeredAgoMs === null ? "ninguna" : `hace ${duration(answeredAgoMs)}`}`,
  ];
  if (answer !== null && answer !== "ok") lines.push(`El último intento falló: ${answer}`);
  lines.push(`Último mensaje: ${text === null ? "ninguno" : `«${text}» (${TEXT_STATES[textState ?? ""] ?? "…"})`}`);
  if (lateMs !== null) lines.push(`Empezó a sonar ${duration(lateMs)} después de crearse`);
  lines.push(`Voz: ${voice ?? "sin probar"}`, `Batería: ${battery} %`);
  if (exempt !== null) lines.push(`Ahorro de batería: ${exempt ? "quitado para esta app" : "PUESTO, hay que quitarlo en los ajustes"}`);
  return lines;
}

const styles = StyleSheet.create({
  page: { padding: 20, paddingTop: (StatusBar.currentHeight ?? 50) + 20, paddingBottom: 60, gap: 14 },
  title: { fontSize: 26, fontWeight: "bold" },
  text: { fontSize: 18, lineHeight: 28 },
  input: { fontSize: 18, borderWidth: 1, borderColor: "#777", padding: 12 },
  row: { flexDirection: "row", alignItems: "center", gap: 12 },
  grow: { flex: 1 },
  option: { borderWidth: 1, borderColor: "#777", paddingVertical: 6, paddingHorizontal: 18 },
  chosen: { backgroundColor: "#1a1a1a", borderColor: "#1a1a1a" },
  chosenText: { color: "#fff", fontWeight: "bold" },
  off: { opacity: 0.5 },
  hint: { fontSize: 15, lineHeight: 22, color: "#444", marginTop: 6 },
  buttons: { gap: 16, marginVertical: 8 },
});
