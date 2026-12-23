import { File, Paths } from "expo-file-system";
import * as Sharing from "expo-sharing";
import { Alert } from "react-native";

import Race from "../modules/race";
import { writeReport } from "./report.ts";

/** Hands the report to whatever app he chooses. Until then it does not leave the phone. */
export async function shareReport(race: string | null) {
  try {
    const file = new File(Paths.cache, "informe-hrun-live.txt");
    file.create({ overwrite: true });
    file.write(writeReport(await Race.readLog(), race));
    await Sharing.shareAsync(file.uri, { mimeType: "text/plain", UTI: "public.plain-text", dialogTitle: "Compartir el informe" });
  } catch (error) {
    Alert.alert("No se ha podido compartir", String(error));
  }
}
