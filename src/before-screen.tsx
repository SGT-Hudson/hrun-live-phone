import { useEffect, useState } from "react";
import { AppState, Linking, PermissionsAndroid, View } from "react-native";

import Race, { type RaceChecks, type RaceStatus } from "../modules/race";
import { type Action, checklist } from "./checklist.ts";
import { cheerLines, FEW } from "./cheers.ts";
import type { Session } from "./session.ts";
import { hour } from "./text.ts";
import { Button, Card, CheckRow, Page, PlayRow, Push, Question, Say } from "./ui.tsx";

interface Props {
  status: RaceStatus;
  session: Session;
  onStart: () => void;
  onUnlink: () => void;
  onDetails: () => void;
  onShare: (() => void) | null;
  /** A link with another code has been opened, and he is asked before it takes the place of this one. */
  question: { text: string; busy: boolean; onYes: () => void; onNo: () => void } | null;
}

/** How often the server is told that this phone is linked and waiting. */
const ASK_MS = 15_000;

export function BeforeScreen({ status, session, onStart, onUnlink, onDetails, onShare, question }: Props) {
  const checks = useChecks();
  const [heard, setHeard] = useState<boolean | null>(null);
  const [leaving, setLeaving] = useState(false);
  const [all, setAll] = useState(false);
  const cheers = cheerLines(checks.cheers);

  useEffect(() => {
    const ask = () => void (AppState.currentState === "active" && Race.ask());
    ask();
    const timer = setInterval(ask, ASK_MS);
    const listener = AppState.addEventListener("change", ask);
    return () => {
      clearInterval(timer);
      listener.remove();
    };
  }, []);

  const act = (what: Action) => {
    if (what === "heard") return setHeard(true);
    if (what === "voice") {
      setHeard(null);
      return void Race.testVoice();
    }
    if (what === "location") return void Race.askForLocation();
    if (what === "exemption") return void Race.askForExemption();
    if (what === "notices") return void askForNotices();
    void Linking.openSettings();
  };

  return (
    // The question comes from outside, at the top: with the list scrolled down it would not be seen.
    <Page key={question ? "asked" : "list"} foot={leaving}>
      <View>
        <Say as="h" accessibilityRole="header">Antes de salir</Say>
        <Say as="sub">{session.startAt === null ? session.label : `${session.label} · sales a las ${hour(session.startAt)}`}</Say>
      </View>
      {question && <Question text={question.text} no="No" yes={question.busy ? "Enlazando…" : "Enlazar"} onNo={question.onNo} onYes={question.onYes} />}
      <Card tight>
        {checklist(status, checks, heard).map((row, at) => (
          <CheckRow key={row.title} row={row} first={at === 0}>
            {row.action && <Button size="mini" title={row.action.label} label={`${row.action.label}: ${row.title}`} onPress={() => act(row.action!.does)} />}
            {row.action?.does === "heard" && <Button size="mini" title="No" label="No: Voz" onPress={() => setHeard(false)} />}
          </CheckRow>
        ))}
      </Card>
      {cheers.length > 0 && (
        <Card>
          <Say as="title" accessibilityRole="header">Prueba el sonido</Say>
          {(all ? cheers : cheers.slice(0, FEW)).map((line) => (
            <PlayRow key={line.id} line={line} onPress={() => void Race.playTest(line.id)} />
          ))}
          {!all && cheers.length > FEW && <Button title={`Ver los ${cheers.length}`} kind="bare" size="mini" onPress={() => setAll(true)} />}
        </Card>
      )}
      <Button title="Empezar" kind="go" size="huge" onPress={onStart} />
      <Say as="sub">Pulsa Empezar en el cajón de salida y bloquea el móvil. No cierres la app deslizándola.</Say>
      {onShare && <Button title="Compartir el informe" onPress={onShare} />}
      <Push />
      {leaving ? (
        <Question text="¿Desenlazar este móvil? Para volver a usarlo hará falta otro código." no="No" yes="Desenlazar" onNo={() => setLeaving(false)} onYes={onUnlink} />
      ) : (
        <Button title="Desenlazar este móvil" kind="bare" onPress={() => setLeaving(true)} />
      )}
      <Button title="Detalles" kind="bare" onPress={onDetails} />
    </Page>
  );
}

/** Headphones that connect, the music that begins: once a second, while somebody is looking. */
function useChecks(): RaceChecks {
  const [checks, setChecks] = useState(() => Race.checks());
  useEffect(() => {
    const timer = setInterval(() => {
      if (AppState.currentState === "active") setChecks(Race.checks());
    }, 1000);
    return () => clearInterval(timer);
  }, []);
  return checks;
}

/** After two refusals Android does not ask again, and it is only in the settings. */
async function askForNotices() {
  const permission = PermissionsAndroid.PERMISSIONS.POST_NOTIFICATIONS;
  const answer = permission ? await PermissionsAndroid.request(permission) : "never_ask_again";
  if (answer === "never_ask_again") await Linking.openSettings();
}
